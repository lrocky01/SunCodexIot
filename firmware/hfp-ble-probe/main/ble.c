#include "probe.h"
#include "standby.h"
#include "input_tx_core.h"
#include <stdlib.h>
#include <string.h>
#include "esp_gap_ble_api.h"
#include "esp_gatts_api.h"
#include "esp_gatt_common_api.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"

/* UUIDs in ESP-IDF's little-endian byte order. */
static const uint8_t service_uuid[16] = {0x01,0x77,0x58,0xc7,0x73,0xc0,0xef,0xb0,0xb1,0x4a,0x83,0x7a,0x01,0x00,0x43,0x4c};
static const uint8_t status_uuid[16]  = {0x01,0x77,0x58,0xc7,0x73,0xc0,0xef,0xb0,0xb1,0x4a,0x83,0x7a,0x02,0x00,0x43,0x4c};
static const uint8_t control_uuid[16] = {0x01,0x77,0x58,0xc7,0x73,0xc0,0xef,0xb0,0xb1,0x4a,0x83,0x7a,0x03,0x00,0x43,0x4c};
static const uint8_t ptt_uuid[16] = {0x01,0x77,0x58,0xc7,0x73,0xc0,0xef,0xb0,0xb1,0x4a,0x83,0x7a,0x04,0x00,0x43,0x4c};
static const uint8_t input_uuid[16] = {0x01,0x77,0x58,0xc7,0x73,0xc0,0xef,0xb0,0xb1,0x4a,0x83,0x7a,0x05,0x00,0x43,0x4c};
static const uint8_t power_uuid[16] = {0x01,0x77,0x58,0xc7,0x73,0xc0,0xef,0xb0,0xb1,0x4a,0x83,0x7a,0x06,0x00,0x43,0x4c};
static const uint8_t power_properties=ESP_GATT_CHAR_PROP_BIT_READ;
static const uint16_t primary_uuid = ESP_GATT_UUID_PRI_SERVICE;
static const uint16_t declaration_uuid = ESP_GATT_UUID_CHAR_DECLARE;
static const uint16_t description_uuid = ESP_GATT_UUID_CHAR_DESCRIPTION;
static const uint16_t cccd_uuid = ESP_GATT_UUID_CHAR_CLIENT_CONFIG;
static const uint8_t status_properties = ESP_GATT_CHAR_PROP_BIT_READ | ESP_GATT_CHAR_PROP_BIT_NOTIFY;
static const uint8_t control_properties = ESP_GATT_CHAR_PROP_BIT_WRITE;
static const uint8_t empty_cccd[2] = {0,0};
static const uint8_t empty_status[PROBE_STATUS_SIZE] = {0};
static const uint8_t empty_control[1] = {0};
static const char status_description[] = "ProbeStatus v2 + PTT v1";
static const char control_description[] = "ProbeControl: 01 ping 02 mic 03 mute 04 tone 05 audio-on 06 audio-off; 10 ready 11 reject 12 lease + u32 session";

enum { SVC, STATUS_DECL, STATUS_VALUE, STATUS_DESC, STATUS_CCCD,
       CONTROL_DECL, CONTROL_VALUE, CONTROL_DESC, PTT_DECL, PTT_VALUE, PTT_CCCD,
       INPUT_DECL, INPUT_VALUE, INPUT_CCCD, POWER_DECL, POWER_VALUE, ATTR_COUNT };
static uint16_t handles[ATTR_COUNT];
static const esp_gatts_attr_db_t attributes[ATTR_COUNT] = {
    [SVC] = {{ESP_GATT_AUTO_RSP}, {ESP_UUID_LEN_16, (uint8_t *)&primary_uuid,
        ESP_GATT_PERM_READ, sizeof(service_uuid), sizeof(service_uuid), (uint8_t *)service_uuid}},
    [STATUS_DECL] = {{ESP_GATT_AUTO_RSP}, {ESP_UUID_LEN_16, (uint8_t *)&declaration_uuid,
        ESP_GATT_PERM_READ, 1, 1, (uint8_t *)&status_properties}},
    [STATUS_VALUE] = {{ESP_GATT_RSP_BY_APP}, {ESP_UUID_LEN_128, (uint8_t *)status_uuid,
        ESP_GATT_PERM_READ, PROBE_STATUS_SIZE, PROBE_STATUS_SIZE, (uint8_t *)empty_status}},
    [STATUS_DESC] = {{ESP_GATT_AUTO_RSP}, {ESP_UUID_LEN_16, (uint8_t *)&description_uuid,
        ESP_GATT_PERM_READ, sizeof(status_description)-1, sizeof(status_description)-1, (uint8_t *)status_description}},
    [STATUS_CCCD] = {{ESP_GATT_RSP_BY_APP}, {ESP_UUID_LEN_16, (uint8_t *)&cccd_uuid,
        ESP_GATT_PERM_READ | ESP_GATT_PERM_WRITE_ENCRYPTED, 2, 2, (uint8_t *)empty_cccd}},
    [CONTROL_DECL] = {{ESP_GATT_AUTO_RSP}, {ESP_UUID_LEN_16, (uint8_t *)&declaration_uuid,
        ESP_GATT_PERM_READ, 1, 1, (uint8_t *)&control_properties}},
    [CONTROL_VALUE] = {{ESP_GATT_RSP_BY_APP}, {ESP_UUID_LEN_128, (uint8_t *)control_uuid,
        ESP_GATT_PERM_WRITE_ENCRYPTED, PROBE_TITLE_PACKET_MAX, 1, (uint8_t *)empty_control}},
    [CONTROL_DESC] = {{ESP_GATT_AUTO_RSP}, {ESP_UUID_LEN_16, (uint8_t *)&description_uuid,
        ESP_GATT_PERM_READ, sizeof(control_description)-1, sizeof(control_description)-1, (uint8_t *)control_description}},
    [PTT_DECL] = {{ESP_GATT_AUTO_RSP}, {ESP_UUID_LEN_16, (uint8_t *)&declaration_uuid,
        ESP_GATT_PERM_READ, 1, 1, (uint8_t *)&status_properties}},
    [PTT_VALUE] = {{ESP_GATT_RSP_BY_APP}, {ESP_UUID_LEN_128, (uint8_t *)ptt_uuid,
        ESP_GATT_PERM_READ_ENCRYPTED, 16, 16, (uint8_t *)empty_status}},
    [PTT_CCCD] = {{ESP_GATT_RSP_BY_APP}, {ESP_UUID_LEN_16, (uint8_t *)&cccd_uuid,
        ESP_GATT_PERM_READ | ESP_GATT_PERM_WRITE_ENCRYPTED, 2, 2, (uint8_t *)empty_cccd}},
    [INPUT_DECL] = {{ESP_GATT_AUTO_RSP}, {ESP_UUID_LEN_16, (uint8_t *)&declaration_uuid,
        ESP_GATT_PERM_READ, 1, 1, (uint8_t *)&status_properties}},
    [INPUT_VALUE] = {{ESP_GATT_RSP_BY_APP}, {ESP_UUID_LEN_128, (uint8_t *)input_uuid,
        ESP_GATT_PERM_READ_ENCRYPTED, 20, 20, (uint8_t *)empty_status}},
    [INPUT_CCCD] = {{ESP_GATT_RSP_BY_APP}, {ESP_UUID_LEN_16, (uint8_t *)&cccd_uuid,
        ESP_GATT_PERM_READ | ESP_GATT_PERM_WRITE_ENCRYPTED, 2, 2, (uint8_t *)empty_cccd}},
    [POWER_DECL] = {{ESP_GATT_AUTO_RSP}, {ESP_UUID_LEN_16, (uint8_t *)&declaration_uuid,
        ESP_GATT_PERM_READ, 1, 1, (uint8_t *)&power_properties}},
    [POWER_VALUE] = {{ESP_GATT_RSP_BY_APP}, {ESP_UUID_LEN_128, (uint8_t *)power_uuid,
        ESP_GATT_PERM_READ_ENCRYPTED, 20, 20, (uint8_t *)empty_status}},
};

static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static esp_gatt_if_t interface = ESP_GATT_IF_NONE;
static uint16_t connection;
static bool connected, encrypted, subscribed, ptt_subscribed, input_subscribed, congested, service_ready;
static uint8_t advertising_pending;
static uint32_t sequence;
static uint32_t input_generation;
static bool input_pending;
static input_tx_t input_tx;
static probe_input_tx_stats_t input_stats;
static esp_ble_adv_params_t advertising = {
    .adv_int_min = 0x40, .adv_int_max = 0x80,
    .adv_type = ADV_TYPE_IND, .own_addr_type = BLE_ADDR_TYPE_PUBLIC,
    .channel_map = ADV_CHNL_ALL, .adv_filter_policy = ADV_FILTER_ALLOW_SCAN_ANY_CON_ANY,
};

uint8_t probe_ble_flags(void)
{
    portENTER_CRITICAL(&lock);
    uint8_t flags = (connected ? 1 : 0) | (encrypted ? 2 : 0) | (subscribed ? 4 : 0);
    portEXIT_CRITICAL(&lock);
    return flags;
}

probe_input_tx_stats_t probe_ble_input_tx_stats(void)
{
    portENTER_CRITICAL(&lock);
    probe_input_tx_stats_t copy=input_stats;
    portEXIT_CRITICAL(&lock);
    return copy;
}

static bool bonded(const esp_bd_addr_t address)
{
    int count = esp_ble_get_bond_device_num();
    if (count <= 0) return false;
    esp_ble_bond_dev_t *devices = calloc((size_t)count, sizeof(*devices));
    if (!devices) return false;
    bool found = false;
    if (esp_ble_get_bond_device_list(&count, devices) == ESP_OK) {
        for (int i = 0; i < count; i++) {
            if (!memcmp(devices[i].bd_addr, address, sizeof(esp_bd_addr_t))) found = true;
        }
    }
    free(devices);
    return found;
}

static void start_advertising(void)
{
    if (probe_standby_requested()) return;
    if (advertising_pending || !service_ready || (probe_ble_flags() & 1)) return;
    esp_err_t err = esp_ble_gap_start_advertising(&advertising);
    if (err != ESP_OK) ESP_LOGW("ble", "advertising start: %s", esp_err_to_name(err));
}

static void gap_event(esp_gap_ble_cb_event_t event, esp_ble_gap_cb_param_t *param)
{
    switch (event) {
    case ESP_GAP_BLE_ADV_DATA_SET_COMPLETE_EVT:
        advertising_pending &= ~1;
        start_advertising();
        break;
    case ESP_GAP_BLE_SCAN_RSP_DATA_SET_COMPLETE_EVT:
        advertising_pending &= ~2;
        start_advertising();
        break;
    case ESP_GAP_BLE_ADV_START_COMPLETE_EVT:
        ESP_LOGI("ble", "advertising status=%u", param->adv_start_cmpl.status);
        break;
    case ESP_GAP_BLE_SEC_REQ_EVT:
        esp_ble_gap_security_rsp(param->ble_security.ble_req.bd_addr,
            probe_pairing_allowed() || bonded(param->ble_security.ble_req.bd_addr));
        break;
    case ESP_GAP_BLE_AUTH_CMPL_EVT:
        portENTER_CRITICAL(&lock);
        encrypted = param->ble_security.auth_cmpl.success;
        portEXIT_CRITICAL(&lock);
        ESP_LOGI("ble", "encryption %s", param->ble_security.auth_cmpl.success ? "OK" : "FAILED");
        if (param->ble_security.auth_cmpl.success) {
            esp_ble_gatts_send_service_change_indication(interface, param->ble_security.auth_cmpl.bd_addr);
            /* Negotiate before SCO starts: the Mac's initial 720ms supervision
             * timeout proved fragile across SCO startup. Use its accepted 30ms
             * interval, no skipped events and a 4s timeout; log the actual result. */
            esp_ble_conn_update_params_t update = {
                .min_int = 24, .max_int = 24, .latency = 0, .timeout = 400,
            };
            memcpy(update.bda, param->ble_security.auth_cmpl.bd_addr, sizeof(update.bda));
            esp_err_t err = esp_ble_gap_update_conn_params(&update);
            ESP_LOGI("ble", "request interval=30ms latency=0 timeout=4000ms: %s", esp_err_to_name(err));
        }
        break;
    case ESP_GAP_BLE_UPDATE_CONN_PARAMS_EVT:
        if (param->update_conn_params.status==0) {
            portENTER_CRITICAL(&lock);
            input_stats.interval=param->update_conn_params.conn_int;
            portEXIT_CRITICAL(&lock);
        }
        ESP_LOGI("ble", "params status=%u interval=%u (1.25ms units) latency=%u timeout=%u (10ms units)",
            param->update_conn_params.status, param->update_conn_params.conn_int,
            param->update_conn_params.latency, param->update_conn_params.timeout);
        break;
    default:
        break;
    }
}

void probe_ble_publish(void)
{
    uint8_t value[PROBE_STATUS_SIZE];
    portENTER_CRITICAL(&lock);
    uint32_t current_sequence = ++sequence;
    bool send = connected && encrypted && subscribed && !congested;
    esp_gatt_if_t target_interface = interface;
    uint16_t target_connection = connection;
    portEXIT_CRITICAL(&lock);
    probe_pack_status(value, current_sequence);
    if (send) {
        esp_err_t err = esp_ble_gatts_send_indicate(target_interface, target_connection,
            handles[STATUS_VALUE], sizeof(value), value, false);
        if (err != ESP_OK) ESP_LOGW("ble", "notify: %s", esp_err_to_name(err));
    }
}

void probe_ble_publish_ptt(void)
{
    static uint8_t last_value[12];
    static int64_t last_sent;
    uint8_t value[16];
    portENTER_CRITICAL(&lock);
    bool send = connected && encrypted && ptt_subscribed && !congested;
    esp_gatt_if_t target = interface; uint16_t conn = connection;
    portEXIT_CRITICAL(&lock);
    if (!send) return;
    probe_pack_ptt(value);
    int64_t now = esp_timer_get_time();
    /* Edges stay prompt; unchanged snapshots need only a 500ms heartbeat.
     * Avoid flooding the shared radio while SCO starts or carries speech. */
    if (!memcmp(last_value, value, sizeof(last_value)) && now - last_sent < 500000) return;
    esp_err_t err = esp_ble_gatts_send_indicate(target, conn, handles[PTT_VALUE], sizeof(value), value, false);
    if (err == ESP_OK) { memcpy(last_value, value, sizeof(last_value)); last_sent = now; }
}

void probe_ble_publish_input(void)
{
    portENTER_CRITICAL(&lock);
    bool send=connected && encrypted && input_subscribed && !congested && !input_pending;
    esp_gatt_if_t target=interface;uint16_t conn=connection;
    uint32_t generation=input_generation;
    uint16_t interval=input_stats.interval;
    portEXIT_CRITICAL(&lock);
    if(!send) return;
    uint8_t value[20];probe_controller_pack(value);
    input_tx_normalize(value);
    int64_t now=esp_timer_get_time();
    bool speaking=probe_ptt_phase()!=0;
    bool sco=probe_hfp_stats().audio>=2 || speaking;
    portENTER_CRITICAL(&lock);
    bool due=generation==input_generation && input_tx_due(&input_tx,value,now,interval,sco,speaking);
    portEXIT_CRITICAL(&lock);
    if(!due) return;
    uint16_t credits=esp_ble_get_cur_sendable_packets_num(conn);
    portENTER_CRITICAL(&lock);
    bool current=generation==input_generation && connected;
    if (current) { input_stats.credits=credits;if (!credits) input_stats.no_credit++; }
    if (current && credits) input_pending=true;
    portEXIT_CRITICAL(&lock);
    if (!current || !credits) return;
    esp_err_t err=esp_ble_gatts_send_indicate(target,conn,handles[INPUT_VALUE],20,value,false);
    portENTER_CRITICAL(&lock);
    if (generation==input_generation) {
        if(err==ESP_OK) {input_tx_sent(&input_tx,value,now);input_stats.submitted++;}
        else {input_pending=false;input_stats.failed++;}
    }
    portEXIT_CRITICAL(&lock);
}

static void gatts_event(esp_gatts_cb_event_t event, esp_gatt_if_t gatts_if,
                        esp_ble_gatts_cb_param_t *param)
{
    switch (event) {
    case ESP_GATTS_REG_EVT: {
        if (param->reg.status != ESP_GATT_OK) { ESP_LOGE("ble", "GATT register failed"); return; }
        interface = gatts_if;
        ESP_ERROR_CHECK(esp_ble_gap_set_device_name(PROBE_NAME));
        esp_ble_adv_data_t adv = {
            .include_name = false, .service_uuid_len = sizeof(service_uuid),
            .p_service_uuid = (uint8_t *)service_uuid,
            .flag = ESP_BLE_ADV_FLAG_GEN_DISC,
        };
        esp_ble_adv_data_t scan = { .set_scan_rsp = true, .include_name = true };
        advertising_pending = 3;
        ESP_ERROR_CHECK(esp_ble_gap_config_adv_data(&adv));
        ESP_ERROR_CHECK(esp_ble_gap_config_adv_data(&scan));
        ESP_ERROR_CHECK(esp_ble_gatts_create_attr_tab(attributes, gatts_if, ATTR_COUNT, 0));
        break;
    }
    case ESP_GATTS_CREAT_ATTR_TAB_EVT:
        if (param->add_attr_tab.status != ESP_GATT_OK || param->add_attr_tab.num_handle != ATTR_COUNT) {
            ESP_LOGE("ble", "attribute table failed"); return;
        }
        memcpy(handles, param->add_attr_tab.handles, sizeof(handles));
        ESP_ERROR_CHECK(esp_ble_gatts_start_service(handles[SVC]));
        break;
    case ESP_GATTS_START_EVT:
        service_ready = param->start.status == ESP_GATT_OK;
        start_advertising();
        break;
    case ESP_GATTS_CONNECT_EVT: {
        portENTER_CRITICAL(&lock);
        connection = param->connect.conn_id;
        connected = true;
        encrypted = subscribed = ptt_subscribed = input_subscribed = congested = false;
        input_generation++;input_pending=false;input_tx.valid=false;
        input_stats=(probe_input_tx_stats_t){.interval=param->connect.conn_params.interval};
        portEXIT_CRITICAL(&lock);
        bool allowed = probe_pairing_allowed() || bonded(param->connect.remote_bda);
        if (!allowed) { esp_ble_gatts_close(gatts_if, param->connect.conn_id); break; }
        ESP_LOGI("ble", "connected handle=%u role=%u interval=%u (1.25ms units) latency=%u timeout=%u (10ms units); requesting encrypted link",
            param->connect.conn_handle, param->connect.link_role,
            param->connect.conn_params.interval, param->connect.conn_params.latency,
            param->connect.conn_params.timeout);
        esp_ble_set_encryption(param->connect.remote_bda, ESP_BLE_SEC_ENCRYPT_NO_MITM);
        break;
    }
    case ESP_GATTS_DISCONNECT_EVT:
        portENTER_CRITICAL(&lock);
        connected = encrypted = subscribed = ptt_subscribed = input_subscribed = congested = false;
        input_generation++;input_pending=false;input_tx.valid=false;input_stats.credits=0;
        portEXIT_CRITICAL(&lock);
        ESP_LOGI("ble", "disconnected reason=0x%02x", param->disconnect.reason);
        start_advertising();
        break;
    case ESP_GATTS_CONGEST_EVT:
        portENTER_CRITICAL(&lock);
        congested = param->congest.congested;
        portEXIT_CRITICAL(&lock);
        break;
    case ESP_GATTS_CONF_EVT:
        /* For notifications this is local stack completion, not a peer ACK. */
        if (param->conf.handle==handles[INPUT_VALUE]) {
            portENTER_CRITICAL(&lock);
            if (connected && param->conf.conn_id==connection) {
                input_pending=false;
                if(param->conf.status!=ESP_GATT_OK) input_stats.failed++;
            }
            portEXIT_CRITICAL(&lock);
        }
        break;
    case ESP_GATTS_READ_EVT: {
        if (!param->read.need_rsp) break;
        esp_gatt_rsp_t response = {0};
        response.attr_value.handle = param->read.handle;
        esp_gatt_status_t result = ESP_GATT_OK;
        if (param->read.offset) result = ESP_GATT_INVALID_OFFSET;
        else if (param->read.handle == handles[STATUS_VALUE]) {
            response.attr_value.len = PROBE_STATUS_SIZE;
            portENTER_CRITICAL(&lock);
            uint32_t current_sequence = sequence;
            portEXIT_CRITICAL(&lock);
            probe_pack_status(response.attr_value.value, current_sequence);
        } else if (param->read.handle == handles[PTT_VALUE]) {
            response.attr_value.len = 16;
            probe_pack_ptt(response.attr_value.value);
        } else if (param->read.handle == handles[POWER_VALUE]) {
            response.attr_value.len=20;probe_power_pack(response.attr_value.value);
        } else if (param->read.handle == handles[INPUT_VALUE]) {
            response.attr_value.len=20;probe_controller_pack(response.attr_value.value);
        } else if (param->read.handle == handles[STATUS_CCCD] || param->read.handle == handles[PTT_CCCD] || param->read.handle == handles[INPUT_CCCD]) {
            response.attr_value.len = 2;
            response.attr_value.value[0] = param->read.handle == handles[PTT_CCCD] ? ptt_subscribed :
                (param->read.handle == handles[INPUT_CCCD] ? input_subscribed : ((probe_ble_flags() & 4) ? 1 : 0));
        } else result = ESP_GATT_READ_NOT_PERMIT;
        esp_ble_gatts_send_response(gatts_if, param->read.conn_id, param->read.trans_id, result, &response);
        break;
    }
    case ESP_GATTS_WRITE_EVT: {
        esp_gatt_status_t result = ESP_GATT_OK;
        if (param->write.is_prep) result = ESP_GATT_REQ_NOT_SUPPORTED;
        else if (param->write.offset) result = ESP_GATT_INVALID_OFFSET;
        else if (!(probe_ble_flags() & 2)) result = ESP_GATT_INSUF_ENCRYPTION;
        else if (param->write.handle == handles[STATUS_CCCD] || param->write.handle == handles[PTT_CCCD] || param->write.handle == handles[INPUT_CCCD]) {
            if (param->write.len != 2) result = ESP_GATT_INVALID_ATTR_LEN;
            else if (param->write.value[1] || param->write.value[0] > 1) result = ESP_GATT_CCC_CFG_ERR;
            else {
                portENTER_CRITICAL(&lock);
                if (param->write.handle == handles[PTT_CCCD]) ptt_subscribed = param->write.value[0] == 1;
                else if(param->write.handle == handles[INPUT_CCCD]) input_subscribed=param->write.value[0]==1;
                else subscribed = param->write.value[0] == 1;
                portEXIT_CRITICAL(&lock);
            }
        } else if (param->write.handle == handles[CONTROL_VALUE]) {
            if (param->write.len != 1 && param->write.len != 5 && param->write.len != 20 &&
                !(param->write.len>=7 && param->write.len<=PROBE_TITLE_PACKET_MAX && param->write.value[0]==0x33)) result = ESP_GATT_INVALID_ATTR_LEN;
            else {
                uint8_t command = param->write.value[0];
                esp_err_t err = ESP_ERR_INVALID_ARG;
                if (param->write.len == 1 && command < 0x10) err = probe_command(command);
                else if ((param->write.len==20 && command>=0x30 && command<=0x34) || command==0x33) err=probe_telemetry_command(param->write.value,param->write.len);
                else if (param->write.len == 5 && command >= 0x10 && command <= 0x12) {
                    const uint8_t *v = param->write.value + 1;
                    uint32_t session = v[0] | ((uint32_t)v[1] << 8) | ((uint32_t)v[2] << 16) | ((uint32_t)v[3] << 24);
                    err = probe_ptt_command(command, session);
                } else if(param->write.len==5 && command==0x20) {
                    const uint8_t *v=param->write.value+1;
                    err=probe_controller_ack(v[0]|((uint32_t)v[1]<<8)|((uint32_t)v[2]<<16)|((uint32_t)v[3]<<24));
                }
                if (err == ESP_ERR_NOT_SUPPORTED) result = ESP_GATT_REQ_NOT_SUPPORTED;
                else if (err != ESP_OK) result = ESP_GATT_ERR_UNLIKELY;
            }
        } else result = ESP_GATT_WRITE_NOT_PERMIT;
        if (param->write.need_rsp) esp_ble_gatts_send_response(gatts_if,
            param->write.conn_id, param->write.trans_id, result, NULL);
        break;
    }
    case ESP_GATTS_EXEC_WRITE_EVT:
        esp_ble_gatts_send_response(gatts_if, param->exec_write.conn_id,
            param->exec_write.trans_id, ESP_GATT_REQ_NOT_SUPPORTED, NULL);
        break;
    default:
        break;
    }
}

esp_err_t probe_ble_init(void)
{
    /* Only ATT payload capacity changes; connection timing/radio policy stays. */
    esp_err_t err = esp_ble_gatt_set_local_mtu(PROBE_TITLE_PACKET_MAX+3);
    if (err != ESP_OK) return err;
    err = esp_ble_gap_register_callback(gap_event);
    if (err != ESP_OK) return err;
    err = esp_ble_gatts_register_callback(gatts_event);
    if (err != ESP_OK) return err;
    esp_ble_auth_req_t auth = ESP_LE_AUTH_BOND;
    esp_ble_io_cap_t io = ESP_IO_CAP_NONE;
    uint8_t key_size = 16, keys = ESP_BLE_ENC_KEY_MASK | ESP_BLE_ID_KEY_MASK;
    if ((err = esp_ble_gap_set_security_param(ESP_BLE_SM_AUTHEN_REQ_MODE, &auth, sizeof(auth))) != ESP_OK) return err;
    if ((err = esp_ble_gap_set_security_param(ESP_BLE_SM_IOCAP_MODE, &io, sizeof(io))) != ESP_OK) return err;
    if ((err = esp_ble_gap_set_security_param(ESP_BLE_SM_MAX_KEY_SIZE, &key_size, sizeof(key_size))) != ESP_OK) return err;
    if ((err = esp_ble_gap_set_security_param(ESP_BLE_SM_SET_INIT_KEY, &keys, sizeof(keys))) != ESP_OK) return err;
    if ((err = esp_ble_gap_set_security_param(ESP_BLE_SM_SET_RSP_KEY, &keys, sizeof(keys))) != ESP_OK) return err;
    return esp_ble_gatts_app_register(0x43);
}
