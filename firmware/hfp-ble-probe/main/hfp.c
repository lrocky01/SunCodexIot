#include "probe.h"
#include <string.h>
#include "esp_gap_bt_api.h"
#include "esp_hf_client_api.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"

static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static probe_hfp_stats_t stats;
static esp_bd_addr_t peer;

probe_hfp_stats_t probe_hfp_stats(void)
{
    portENTER_CRITICAL(&lock);
    probe_hfp_stats_t copy = stats;
    portEXIT_CRITICAL(&lock);
    return copy;
}

void probe_hfp_set_pairing(bool allowed)
{
    esp_err_t err = esp_bt_gap_set_scan_mode(ESP_BT_CONNECTABLE,
        allowed ? ESP_BT_GENERAL_DISCOVERABLE : ESP_BT_NON_DISCOVERABLE);
    if (err != ESP_OK) ESP_LOGW("hfp", "discovery mode: %s", esp_err_to_name(err));
}

static void gap_event(esp_bt_gap_cb_event_t event, esp_bt_gap_cb_param_t *param)
{
    switch (event) {
    case ESP_BT_GAP_CFM_REQ_EVT:
        esp_bt_gap_ssp_confirm_reply(param->cfm_req.bda, probe_pairing_allowed());
        break;
    case ESP_BT_GAP_PIN_REQ_EVT:
        /* Modern Mac pairing uses SSP. Do not accept a universal legacy PIN. */
        esp_bt_gap_pin_reply(param->pin_req.bda, false, 0, NULL);
        break;
    case ESP_BT_GAP_AUTH_CMPL_EVT:
        ESP_LOGI("hfp", "pairing %s", param->auth_cmpl.stat == ESP_BT_STATUS_SUCCESS ? "OK" : "FAILED");
        if (param->auth_cmpl.stat == ESP_BT_STATUS_SUCCESS && probe_hfp_stats().service == 0) {
            esp_err_t err = probe_hfp_connect(param->auth_cmpl.bda);
            ESP_LOGI("hfp", "request service connection: %s", esp_err_to_name(err));
        }
        break;
    default:
        break;
    }
}

static void hfp_event(esp_hf_client_cb_event_t event, esp_hf_client_cb_param_t *param)
{
    switch (event) {
    case ESP_HF_CLIENT_CONNECTION_STATE_EVT:
        portENTER_CRITICAL(&lock);
        stats.service = param->conn_stat.state;
        memcpy(peer, param->conn_stat.remote_bda, sizeof(peer));
        portEXIT_CRITICAL(&lock);
        ESP_LOGI("hfp", "service=%u (3=SLC ready)", (unsigned)param->conn_stat.state);
        if (param->conn_stat.state == ESP_HF_CLIENT_CONNECTION_STATE_DISCONNECTED) {
            portENTER_CRITICAL(&lock);
            stats.audio = ESP_HF_CLIENT_AUDIO_STATE_DISCONNECTED;
            portEXIT_CRITICAL(&lock);
            probe_audio_set_link(false, 16000);
            probe_audio_set_source(SOURCE_MUTE);
        }
        break;
    case ESP_HF_CLIENT_AUDIO_STATE_EVT: {
        uint8_t state = param->audio_stat.state;
        portENTER_CRITICAL(&lock);
        stats.audio = state;
        portEXIT_CRITICAL(&lock);
        bool connected = state == ESP_HF_CLIENT_AUDIO_STATE_CONNECTED
                      || state == ESP_HF_CLIENT_AUDIO_STATE_CONNECTED_MSBC;
        unsigned rate = state == ESP_HF_CLIENT_AUDIO_STATE_CONNECTED_MSBC ? 16000 : 8000;
        probe_audio_set_link(connected, rate);
        ESP_LOGI("hfp", "audio=%u codec=%s PCM=%uHz", state,
            connected ? (rate == 16000 ? "mSBC" : "CVSD") : "none", rate);
        break;
    }
    case ESP_HF_CLIENT_PROF_STATE_EVT:
        ESP_LOGI("hfp", "profile init/deinit event received");
        break;
    default:
        break;
    }
}

esp_err_t probe_hfp_request_audio(bool connect)
{
    esp_bd_addr_t target;
    portENTER_CRITICAL(&lock);
    bool ready = stats.service == ESP_HF_CLIENT_CONNECTION_STATE_SLC_CONNECTED;
    memcpy(target, peer, sizeof(target));
    portEXIT_CRITICAL(&lock);
    if (!ready) return ESP_ERR_INVALID_STATE;
    return connect ? esp_hf_client_connect_audio(target) : esp_hf_client_disconnect_audio(target);
}

esp_err_t probe_hfp_connect(const uint8_t address[6])
{
    if (probe_hfp_stats().service != ESP_HF_CLIENT_CONNECTION_STATE_DISCONNECTED) return ESP_ERR_INVALID_STATE;
    esp_bd_addr_t target;
    memcpy(target, address, sizeof(target));
    return esp_hf_client_connect(target);
}

esp_err_t probe_hfp_init(void)
{
    esp_err_t err = esp_bt_gap_register_callback(gap_event);
    if (err != ESP_OK) return err;
    esp_bt_io_cap_t cap = ESP_BT_IO_CAP_NONE;
    err = esp_bt_gap_set_security_param(ESP_BT_SP_IOCAP_MODE, &cap, sizeof(cap));
    if (err != ESP_OK) return err;
    esp_bt_cod_t cod = {
        .major = ESP_BT_COD_MAJOR_DEV_AV,
        .minor = 1, /* Wearable headset. */
        .service = ESP_BT_COD_SRVC_AUDIO | ESP_BT_COD_SRVC_CAPTURING | ESP_BT_COD_SRVC_RENDERING,
    };
    err = esp_bt_gap_set_cod(cod, ESP_BT_SET_COD_ALL);
    if (err != ESP_OK) return err;
    err = esp_hf_client_register_callback(hfp_event);
    if (err != ESP_OK) return err;
    return esp_hf_client_init();
}
