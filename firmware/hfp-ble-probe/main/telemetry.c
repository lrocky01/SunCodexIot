#include "probe.h"
#include "telemetry_core.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/portmacro.h"
#include "esp_log.h"

static probe_telemetry_t state;
static probe_title_transfer_t title_transfer;
static portMUX_TYPE lock=portMUX_INITIALIZER_UNLOCKED;
esp_err_t probe_telemetry_command(const uint8_t *data, size_t len)
{
    if (!data || len<2 || len>PROBE_TITLE_PACKET_MAX) return ESP_ERR_INVALID_ARG;
    uint32_t now=(uint32_t)(esp_timer_get_time()/1000);
    portENTER_CRITICAL(&lock);
    bool ok=data[0]>=0x32 ? probe_title_apply(&state,&title_transfer,data,len) : probe_telemetry_apply(&state,data,len,now);
    portEXIT_CRITICAL(&lock);
    if (ok && (data[0]==0x30 || data[0]==0x31 || data[0]==0x34)) probe_display_refresh();
    if (ok && data[0]==0x34) ESP_LOGI("telemetry","title committed generation=%u",data[2]|((unsigned)data[3]<<8));
    if (ok && data[0]==0x30) ESP_LOGI("telemetry","status=%u flags=0x%02x week_remaining=%u reset=%lu",data[2],data[3],data[4],(unsigned long)(data[5]|((uint32_t)data[6]<<8)|((uint32_t)data[7]<<16)|((uint32_t)data[8]<<24)));
    return ok ? ESP_OK : ESP_ERR_INVALID_ARG;
}
probe_telemetry_t probe_telemetry_state(void)
{
    portENTER_CRITICAL(&lock);
    probe_telemetry_t copy=state;
    portEXIT_CRITICAL(&lock);
    return probe_telemetry_visible(copy,(uint32_t)(esp_timer_get_time()/1000),(probe_ble_flags()&3)==3);
}
