#include "probe.h"
#include "display_render.h"
#include "standby.h"
#include "driver/i2c_master.h"
#include "driver/spi_master.h"
#include "esp_check.h"
#include "esp_heap_caps.h"
#include "esp_lcd_panel_io.h"
#include "esp_lcd_panel_ops.h"
#include "esp_lcd_panel_vendor.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "esp_private/esp_clk.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include <string.h>

#define STRIP_ROWS 12
static esp_lcd_panel_handle_t panel;
static SemaphoreHandle_t transferred;
static uint16_t *strip;
static const char *TAG = "display";
static i2c_master_dev_handle_t axp;
static bool power_adc_ready;
static probe_power_t power_state;
static portMUX_TYPE power_lock=portMUX_INITIALIZER_UNLOCKED;
static probe_power_t power_snapshot;
static uint32_t last_activity_ms;
static unsigned backlight_mv=PROBE_BACKLIGHT_MV;
static TaskHandle_t display_task_handle;
/* Optional read-only diagnostic: only a POWER characteristic read requests an
   AXP read at the display owner's next loop boundary. No periodic extra I2C. */
static bool lcd_query_pending,lcd_registers_valid,lcd_transfer_fault;
static uint8_t lcd_outputs,lcd_voltage;
static uint32_t lcd_registers_at;

void probe_display_refresh(void)
{
    portENTER_CRITICAL(&power_lock);TaskHandle_t task=display_task_handle;portEXIT_CRITICAL(&power_lock);
    if (task && task!=xTaskGetCurrentTaskHandle()) xTaskNotifyGive(task);
}

void probe_display_activity(void)
{
    probe_standby_activity();
    uint32_t now=(uint32_t)(esp_timer_get_time()/1000);
    portENTER_CRITICAL(&power_lock);last_activity_ms=now;TaskHandle_t task=display_task_handle;portEXIT_CRITICAL(&power_lock);
    /* Busy display refresh records activity too; never wake this task itself. */
    if (task && task!=xTaskGetCurrentTaskHandle()) xTaskNotifyGive(task);
}

static esp_err_t backlight_update(uint32_t now,bool busy)
{
    portENTER_CRITICAL(&power_lock);
    uint32_t last=last_activity_ms;unsigned actual=backlight_mv;
    portEXIT_CRITICAL(&power_lock);
    unsigned target=probe_backlight_target(now,last,busy);
    /* Zero means neither a valid LDO voltage nor a safe way to turn off LCD.
       Reject before unsigned (target-1800) can wrap to a 2400mV register code. */
    if (target<1800 || target>3300 || target%100) return ESP_ERR_INVALID_ARG;
    /* CPU and backlight remain fixed, including during physical input. */
    if (target==actual) return ESP_OK;
    /* AXP192 28h high nibble is LDO2/backlight. Preserve LDO3/panel. */
    uint8_t reg=0x28,value=0;
    esp_err_t err=i2c_master_transmit_receive(axp,&reg,1,&value,1,10);
    if (err!=ESP_OK) return err;
    uint8_t data[]={reg,(value&15U)|(((target-1800)/100)<<4)};
    err=i2c_master_transmit(axp,data,sizeof(data),10);
    if (err!=ESP_OK) return err;
    err=i2c_master_transmit_receive(axp,&reg,1,&value,1,10);
    if (err!=ESP_OK) return err;
    actual=1800+(value>>4)*100;
    if (actual!=target || (value&15U)!=(data[1]&15U)) return ESP_ERR_INVALID_STATE;
    portENTER_CRITICAL(&power_lock);backlight_mv=actual;portEXIT_CRITICAL(&power_lock);
    ESP_LOGI(TAG,"backlight=%umV after idle=%lums; panel LDO3 preserved",actual,(unsigned long)(now-last));
    return ESP_OK;
}


static void power_put16(uint8_t *p,unsigned value) {p[0]=value;p[1]=value>>8;}
void probe_power_pack(uint8_t out[20])
{
    uint32_t now=(uint32_t)(esp_timer_get_time()/1000);
    portENTER_CRITICAL(&power_lock);
    probe_power_t value=power_snapshot;unsigned light=backlight_mv;
    bool registers=lcd_registers_valid && (uint32_t)(now-lcd_registers_at)<=15000;
    uint8_t outputs=lcd_outputs,voltage=lcd_voltage;
    bool fault=lcd_transfer_fault;
    lcd_query_pending=true;
    portEXIT_CRITICAL(&power_lock);
    value=probe_power_visible(value,now);
    if (registers) light=1800+(voltage>>4)*100;
    memset(out,0,20);out[0]=1;
    /* Low three legacy power flags and the 20-byte layout stay compatible.
       High bits: diagnostic supported, SPI fault, LDO3, LDO2, registers fresh.
       The voltage is an AXP register setting, not an electrical measurement. */
    out[1]=(value.valid?1:0)|(value.charging?2:0)|(value.external_power?4:0)|0x80U|
        (fault?0x40U:0)|(registers?8U:0)|
        (registers && (outputs&4U)?0x10U:0)|(registers && (outputs&8U)?0x20U:0);
    out[2]=value.at_ms;out[3]=value.at_ms>>8;out[4]=value.at_ms>>16;out[5]=value.at_ms>>24;
    power_put16(out+6,value.millivolts);power_put16(out+8,value.charge_raw);power_put16(out+10,value.discharge_raw);
    power_put16(out+12,(unsigned)(esp_clk_cpu_freq()/1000000));power_put16(out+14,light);
    out[16]=probe_hfp_stats().service;out[17]=probe_ble_flags();out[18]=probe_audio_stats().source;out[19]=probe_ptt_phase();
}

static void lcd_query_poll(uint32_t now)
{
    portENTER_CRITICAL(&power_lock);bool query=lcd_query_pending;lcd_query_pending=false;portEXIT_CRITICAL(&power_lock);
    if (!query) return;
    uint8_t reg=0x12,outputs=0,voltage=0;
    esp_err_t err=i2c_master_transmit_receive(axp,&reg,1,&outputs,1,10);
    reg=0x28;
    if (err==ESP_OK) err=i2c_master_transmit_receive(axp,&reg,1,&voltage,1,10);
    portENTER_CRITICAL(&power_lock);
    lcd_registers_valid=err==ESP_OK;lcd_registers_at=now;
    lcd_outputs=outputs;lcd_voltage=voltage;
    portEXIT_CRITICAL(&power_lock);
}


static esp_err_t power_enable_adc(void)
{
    /* Enable voltage/current ADC and battery detection only. Preserve output,
       charge voltage/current, ADC rate and all other register bits. */
    const uint8_t regs[]={0x82,0x32},masks[]={0xc0,0x40};
    for (unsigned i=0;i<2;i++) {
        uint8_t value;
        esp_err_t err=i2c_master_transmit_receive(axp,regs+i,1,&value,1,10);
        if (err!=ESP_OK) return err;
        if ((value&masks[i])!=masks[i]) {
            uint8_t data[]={regs[i],value|masks[i]};
            err=i2c_master_transmit(axp,data,2,10);
            if (err!=ESP_OK) return err;
        }
    }
    return ESP_OK;
}
static void power_poll(uint32_t now)
{
    static bool sampled;
    static uint32_t last;
    if (sampled && (uint32_t)(now-last)<5000) return;
    sampled=true;last=now;
    if (!power_adc_ready) {
        power_adc_ready=power_enable_adc()==ESP_OK;
        if (!power_adc_ready) { ESP_LOGW("power","battery ADC unavailable; showing unknown");return; }
    }
    uint8_t status[2]={0},adc[6]={0},reg=0;
    esp_err_t err=i2c_master_transmit_receive(axp,&reg,1,status,2,10);
    reg=0x78;
    if (err==ESP_OK) err=i2c_master_transmit_receive(axp,&reg,1,adc,sizeof(adc),10);
    bool valid=probe_power_sample(&power_state,status,adc,err==ESP_OK,now);
    if (valid) ESP_LOGI("power","vbat=%umV estimate=%u%% charge=%u external=%u charge_raw=%u status=%02x/%02x",
        power_state.millivolts,power_state.percent,power_state.charging,power_state.external_power,
        power_state.charge_raw,status[0],status[1]);
    else ESP_LOGW("power","battery reading unavailable: %s status=%02x/%02x",esp_err_to_name(err),status[0],status[1]);
    portENTER_CRITICAL(&power_lock);power_snapshot=power_state;portEXIT_CRITICAL(&power_lock);
}

static esp_err_t screen_power(void)
{
    i2c_master_bus_handle_t bus;
    i2c_master_bus_config_t config = {
        .i2c_port = I2C_NUM_0, .sda_io_num = 21, .scl_io_num = 22,
        .clk_source = I2C_CLK_SRC_DEFAULT, .glitch_ignore_cnt = 7,
        .flags.enable_internal_pullup = true,
    };
    ESP_RETURN_ON_ERROR(i2c_new_master_bus(&config, &bus), TAG, "internal I2C");
    i2c_device_config_t device = {
        .dev_addr_length = I2C_ADDR_BIT_LEN_7, .device_address = 0x34, .scl_speed_hz = 100000,
    };
    ESP_RETURN_ON_ERROR(i2c_master_bus_add_device(bus, &device, &axp), TAG, "AXP192 device");
    uint8_t reg = 0x12, enabled;
    ESP_RETURN_ON_ERROR(i2c_master_transmit_receive(axp, &reg, 1, &enabled, 1, 100), TAG, "read screen power");
    /* LDO2/3 screen supply; preserve other output and charging settings. */
    uint8_t voltage[] = {0x28, (((PROBE_BACKLIGHT_MV-1800)/100)<<4)|0x0c};
    uint8_t power[] = {0x12, enabled | 0x0c};
    ESP_RETURN_ON_ERROR(i2c_master_transmit(axp, voltage, sizeof(voltage), 100), TAG, "screen voltage");
    ESP_RETURN_ON_ERROR(i2c_master_transmit(axp, power, sizeof(power), 100), TAG, "screen power");
    /* Board schematic MIC_VCC uses AXP GPIO0 LDO: 3.3V, as in M5 AXP192::begin.
     * These are PMIC register numbers, unrelated to ESP32 shared GPIO0. */
    uint8_t mic_voltage[] = {0x91, 0xf0}, mic_power[] = {0x90, 0x02};
    ESP_RETURN_ON_ERROR(i2c_master_transmit(axp, mic_voltage, 2, 100), TAG, "mic voltage");
    ESP_RETURN_ON_ERROR(i2c_master_transmit(axp, mic_power, 2, 100), TAG, "mic supply");
    uint8_t actual;
    ESP_RETURN_ON_ERROR(i2c_master_transmit_receive(axp, &reg, 1, &actual, 1, 100), TAG, "verify screen power");
    ESP_RETURN_ON_FALSE((actual & 0x0c) == 0x0c, ESP_ERR_INVALID_STATE, TAG, "screen LDOs not enabled");
    reg=0x28;
    ESP_RETURN_ON_ERROR(i2c_master_transmit_receive(axp, &reg, 1, &actual, 1, 100), TAG, "verify fixed backlight");
    ESP_RETURN_ON_FALSE(actual==voltage[1], ESP_ERR_INVALID_STATE, TAG, "fixed backlight voltage mismatch");
    ESP_LOGI(TAG, "AXP192 screen LDO2/3 enabled; backlight=%umV fixed; internal SDA21/SCL22; MIC_VCC LDOio0=3.3V enabled", PROBE_BACKLIGHT_MV);
    power_adc_ready=power_enable_adc()==ESP_OK;
    vTaskDelay(pdMS_TO_TICKS(20));
    return ESP_OK;
}

static bool color_done(esp_lcd_panel_io_handle_t io, esp_lcd_panel_io_event_data_t *event, void *ctx)
{
    (void)io; (void)event;
    BaseType_t wake = pdFALSE;
    xSemaphoreGiveFromISR((SemaphoreHandle_t)ctx, &wake);
    return wake == pdTRUE;
}

static void display_task(void *arg)
{
    (void)arg;
    bool first = true;
    uint32_t previous = 0;
    int previous_clock=-2;
    uint8_t previous_percent=255;
    probe_telemetry_t previous_codex={0};
    for (;;) {
        uint32_t now=(uint32_t)(esp_timer_get_time()/1000);
        power_poll(now);
        lcd_query_poll(now);
        bool busy=probe_ptt_phase()!=0 || probe_audio_stats().mic_active || probe_joy_stats().fault;
        /* Busy is a sleep inhibitor, not a synthetic physical action. */
        probe_standby_poll(axp,probe_power_visible(power_state,now),
            busy || probe_hfp_stats().audio>=2 || probe_audio_stats().source!=SOURCE_MUTE);
        esp_err_t light_error=backlight_update(now,busy);
        if (light_error!=ESP_OK) {
            static uint32_t last_error;
            if ((uint32_t)(now-last_error)>=5000) {
                ESP_LOGW(TAG,"backlight update failed: %s",esp_err_to_name(light_error));last_error=now;
            }
        }
        probe_audio_stats_t audio = probe_audio_stats();
        probe_hfp_stats_t hfp = probe_hfp_stats();
        probe_controller_stats_t controller=probe_controller_stats();
        probe_screen_state_t state = {
            .source = audio.source, .hfp_service = hfp.service, .audio = hfp.audio,
            .ble_flags = probe_ble_flags(), .pairing = probe_pairing_allowed(),
            .ptt_phase = probe_ptt_phase(), .mic_active = audio.mic_active, .joy_fault = probe_joy_stats().fault,
            .gyro_enabled=controller.gyro_enabled,.gyro_ready=controller.imu_ready && controller.gyro_calibrated,
            .calibrating=!controller.joy_calibrated || (controller.gyro_enabled && !controller.gyro_calibrated),
            .codex=probe_telemetry_state(),
            .power=probe_power_visible(power_state,now),.now_ms=now,
        };
        uint32_t signature = state.source | (state.hfp_service << 2) | (state.audio << 5)
                           | (state.ble_flags << 8) | (state.pairing << 12) | (state.mic_active << 13) | (state.joy_fault << 14) | (state.ptt_phase << 16)
                           | (state.gyro_enabled<<20) | (state.gyro_ready<<21) | (state.calibrating<<22)
                           | (state.power.valid<<23) | (state.power.charging<<24) | (state.power.external_power<<25);
        int clock=probe_clock_minute(&state.codex,now);
        bool codex_changed=state.codex.status!=previous_codex.status || state.codex.flags!=previous_codex.flags ||
            state.codex.remaining!=previous_codex.remaining || state.codex.reset_at!=previous_codex.reset_at ||
            state.codex.timezone_minutes!=previous_codex.timezone_minutes || strcmp(state.codex.short_id,previous_codex.short_id) ||
            state.codex.title_revision!=previous_codex.title_revision;
        if (first || signature != previous || codex_changed || clock!=previous_clock || state.power.percent!=previous_percent) {
            for (int y = 0; y < PROBE_LCD_HEIGHT; y += STRIP_ROWS) {
                probe_screen_render(strip, y, STRIP_ROWS, &state);
                esp_err_t err = esp_lcd_panel_draw_bitmap(panel, 0, y, PROBE_LCD_WIDTH, y + STRIP_ROWS, strip);
                if (err != ESP_OK || xSemaphoreTake(transferred, pdMS_TO_TICKS(500)) != pdTRUE) {
                    /* Never reuse a DMA buffer if transfer completion is unknown. */
                    portENTER_CRITICAL(&power_lock);lcd_transfer_fault=true;portEXIT_CRITICAL(&power_lock);
                    ESP_LOGE(TAG, "LCD transfer failed or timed out; display task stopped");
                    vTaskDelete(NULL);
                }
            }
            previous = signature;
            previous_clock=clock;previous_percent=state.power.percent;
            previous_codex=state.codex;
            first = false;
            ESP_LOGI(TAG, "frame source=%u HFP=%u audio=%u BLE=0x%02x pair=%u",
                state.source, state.hfp_service, state.audio, state.ble_flags, state.pairing);
            ESP_LOGI(TAG,"Codex frame state=%u flags=0x%02x remaining=%u reset=%lu target=%s",state.codex.status,state.codex.flags,state.codex.remaining,(unsigned long)state.codex.reset_at,state.codex.short_id);
            ESP_LOGI(TAG,"header clock=%d battery=%s%u%% charging=%u icons mic=%u joy_fault=%u",clock,
                state.power.valid?"":"unknown/",state.power.percent,state.power.charging,state.mic_active,state.joy_fault);
        }
        ulTaskNotifyTake(pdTRUE,pdMS_TO_TICKS(200));
    }
}

esp_err_t probe_display_init(void)
{
    ESP_RETURN_ON_ERROR(screen_power(), TAG, "screen supply");
    spi_bus_config_t bus = {
        .mosi_io_num = 15, .miso_io_num = -1, .sclk_io_num = 13,
        .quadwp_io_num = -1, .quadhd_io_num = -1,
        .max_transfer_sz = PROBE_LCD_WIDTH * STRIP_ROWS * sizeof(uint16_t),
    };
    ESP_RETURN_ON_ERROR(spi_bus_initialize(SPI2_HOST, &bus, SPI_DMA_CH_AUTO), TAG, "LCD SPI");
    transferred = xSemaphoreCreateBinary();
    ESP_RETURN_ON_FALSE(transferred, ESP_ERR_NO_MEM, TAG, "LCD semaphore");
    esp_lcd_panel_io_handle_t io;
    esp_lcd_panel_io_spi_config_t io_config = {
        .dc_gpio_num = 23, .cs_gpio_num = 5, .pclk_hz = 20000000, .spi_mode = 0,
        .lcd_cmd_bits = 8, .lcd_param_bits = 8, .trans_queue_depth = 1,
        .on_color_trans_done = color_done, .user_ctx = transferred,
    };
    ESP_RETURN_ON_ERROR(esp_lcd_new_panel_io_spi((esp_lcd_spi_bus_handle_t)SPI2_HOST, &io_config, &io), TAG, "LCD IO");
    esp_lcd_panel_dev_config_t device = {
        .reset_gpio_num = 18, .rgb_ele_order = LCD_RGB_ELEMENT_ORDER_RGB,
        .bits_per_pixel = 16, .data_endian = LCD_RGB_DATA_ENDIAN_LITTLE,
    };
    ESP_RETURN_ON_ERROR(esp_lcd_new_panel_st7789(io, &device, &panel), TAG, "ST7789");
    ESP_RETURN_ON_ERROR(esp_lcd_panel_reset(panel), TAG, "LCD reset");
    ESP_RETURN_ON_ERROR(esp_lcd_panel_init(panel), TAG, "LCD init");
    vTaskDelay(pdMS_TO_TICKS(20));
    /* M5StickC-Plus panel electrical setup, following its pinned ST7789_Init.h. */
    static const struct { uint8_t command, count, data[14]; } setup[] = {
        {0xb6,2,{0x0a,0x82}}, {0xb2,5,{0x0c,0x0c,0x00,0x33,0x33}},
        {0xb7,1,{0x35}}, {0xbb,1,{0x28}}, {0xc0,1,{0x0c}}, {0xc2,2,{0x01,0xff}},
        {0xc3,1,{0x10}}, {0xc4,1,{0x20}}, {0xc6,1,{0x0f}}, {0xd0,2,{0xa4,0xa1}},
        {0xe0,14,{0xd0,0x00,0x02,0x07,0x0a,0x28,0x32,0x44,0x42,0x06,0x0e,0x12,0x14,0x17}},
        {0xe1,14,{0xd0,0x00,0x02,0x07,0x0a,0x28,0x31,0x54,0x47,0x0e,0x1c,0x17,0x1b,0x1e}},
    };
    for (size_t i = 0; i < sizeof(setup) / sizeof(setup[0]); i++) {
        ESP_RETURN_ON_ERROR(esp_lcd_panel_io_tx_param(io, setup[i].command, setup[i].data, setup[i].count), TAG, "panel setup");
    }
    ESP_RETURN_ON_ERROR(esp_lcd_panel_io_tx_param(io, 0x13, NULL, 0), TAG, "normal mode");
    ESP_RETURN_ON_ERROR(esp_lcd_panel_invert_color(panel, true), TAG, "LCD inversion");
    ESP_RETURN_ON_ERROR(esp_lcd_panel_set_gap(panel, 52, 40), TAG, "LCD offset");
    ESP_RETURN_ON_ERROR(esp_lcd_panel_disp_on_off(panel, true), TAG, "LCD on");
    strip = heap_caps_malloc(PROBE_LCD_WIDTH * STRIP_ROWS * sizeof(uint16_t), MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);
    ESP_RETURN_ON_FALSE(strip, ESP_ERR_NO_MEM, TAG, "LCD strip buffer");
    ESP_RETURN_ON_FALSE(xTaskCreate(display_task, "status_lcd", 6144, NULL, 2, &display_task_handle) == pdPASS,
        ESP_ERR_NO_MEM, TAG, "LCD task");
    ESP_LOGI(TAG, "ST7789 135x240 ready; 3240-byte strip; shared GPIO0/26 untouched");
    return ESP_OK;
}
