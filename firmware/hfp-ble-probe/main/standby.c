#include "probe.h"
#include "standby.h"
#include "standby_core.h"
#include "driver/gpio.h"
#include "driver/rtc_io.h"
#include "esp_attr.h"
#include "esp_bt.h"
#include "esp_bt_main.h"
#include "esp_log.h"
#include "esp_sleep.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <string.h>

static RTC_DATA_ATTR standby_retained_t retained;
/* RTC_DATA is reinitialized on software reset; only this one-shot guard must
   survive esp_restart() after a partially completed power transition. */
static RTC_NOINIT_ATTR uint32_t restart_guard;
static portMUX_TYPE lock=portMUX_INITIALIZER_UNLOCKED;
static uint32_t last_activity;
static bool requested,failed,wake_guard,restore;
static unsigned ready;
static standby_retained_t restored;
static uint32_t now_ms(void) { return (uint32_t)(esp_timer_get_time()/1000); }
static const char *TAG="standby";

static esp_err_t read_reg(i2c_master_dev_handle_t axp,uint8_t reg,uint8_t *value)
{ return i2c_master_transmit_receive(axp,&reg,1,value,1,20); }
static esp_err_t write_reg(i2c_master_dev_handle_t axp,uint8_t reg,uint8_t value)
{ uint8_t data[]={reg,value};return i2c_master_transmit(axp,data,2,20); }
static bool battery_only(i2c_master_dev_handle_t axp)
{
    uint8_t supply=0,battery=0;
    return read_reg(axp,0x00,&supply)==ESP_OK && read_reg(axp,0x01,&battery)==ESP_OK &&
        !(supply&0xa0U) && (battery&0x20U);
}
static esp_err_t power_off(i2c_master_dev_handle_t axp)
{
    /* Recheck at the actual power boundary; charging/unknown power never shuts down. */
    if (!battery_only(axp)) return ESP_ERR_INVALID_STATE;
    uint8_t value;
    esp_err_t err=read_reg(axp,0x32,&value);
    if (err!=ESP_OK) return err;
    retained.magic=0;
    ESP_LOGI(TAG,"idle limit reached; requesting AXP192 power off");
    err=write_reg(axp,0x32,value|0x80U);
    if (err!=ESP_OK) return err;
    vTaskDelay(pdMS_TO_TICKS(500));
    return ESP_ERR_INVALID_STATE; /* Reached only if the PMIC did not cut power. */
}
void probe_standby_boot(void)
{
    esp_sleep_wakeup_cause_t cause=esp_sleep_get_wakeup_cause();
    bool deep=esp_reset_reason()==ESP_RST_DEEPSLEEP;
    bool saved=standby_saved_valid(&retained);
    wake_guard=(deep && cause==ESP_SLEEP_WAKEUP_EXT0) ||
        (esp_reset_reason()==ESP_RST_SW && restart_guard==0x57414b45U);
    restart_guard=0;
    restore=saved && deep;
    if (restore) restored=retained;
    retained.magic=0;
    rtc_gpio_deinit(GPIO_NUM_0);rtc_gpio_deinit(GPIO_NUM_26);rtc_gpio_deinit(GPIO_NUM_37);
    gpio_set_direction(GPIO_NUM_37,GPIO_MODE_INPUT);gpio_set_direction(GPIO_NUM_39,GPIO_MODE_INPUT);
    bool button=!gpio_get_level(GPIO_NUM_37) || !gpio_get_level(GPIO_NUM_39);
    if (deep && button) wake_guard=true;
    if (deep && cause==ESP_SLEEP_WAKEUP_TIMER && saved && !button) {
        /* Minimal timer boot: no LCD, Bluetooth, microphone or NVS initialization. */
        i2c_master_bus_handle_t bus=NULL;
        i2c_master_dev_handle_t axp=NULL;
        i2c_master_bus_config_t config={.i2c_port=I2C_NUM_0,.sda_io_num=21,.scl_io_num=22,
            .clk_source=I2C_CLK_SRC_DEFAULT,.glitch_ignore_cnt=7,.flags.enable_internal_pullup=true};
        i2c_device_config_t device={.dev_addr_length=I2C_ADDR_BIT_LEN_7,.device_address=0x34,.scl_speed_hz=100000};
        esp_err_t err=i2c_new_master_bus(&config,&bus);
        if (err==ESP_OK) err=i2c_master_bus_add_device(bus,&device,&axp);
        if (err==ESP_OK) err=power_off(axp);
        ESP_LOGW(TAG,"timer shutdown skipped/failed (%s); normal boot",esp_err_to_name(err));
        if (axp) i2c_master_bus_rm_device(axp);
        if (bus) i2c_del_master_bus(bus);
    }
    last_activity=now_ms();
    ESP_LOGI(TAG,"idle sleep=600s/off=3600s; battery only; wake=%d A-guard=%u",cause,wake_guard);
}
void probe_standby_restore_controller(void)
{
    if (!restore) return;
    probe_controller_set_fine_speed(restored.fine_speed);
    if (restored.gyro) probe_controller_toggle_gyro();
    restore=false;
}
void probe_standby_activity(void)
{
    uint32_t now=now_ms();
    portENTER_CRITICAL(&lock);last_activity=now;portEXIT_CRITICAL(&lock);
}
bool probe_standby_requested(void)
{
    portENTER_CRITICAL(&lock);bool value=requested;portEXIT_CRITICAL(&lock);return value;
}
bool probe_standby_gate(unsigned owner)
{
    portENTER_CRITICAL(&lock);bool value=requested;if (value) ready|=owner;portEXIT_CRITICAL(&lock);return value;
}
void probe_standby_capture_ready(bool ok)
{
    portENTER_CRITICAL(&lock);ready|=STANDBY_CAPTURE;failed|=!ok;portEXIT_CRITICAL(&lock);
}
bool probe_standby_consume_buttons(bool a,bool b) { return standby_consume_wake(&wake_guard,a,b); }
static void restart_after_transition_error(esp_err_t err)
{
    ESP_LOGE(TAG,"sleep transition failed (%s); restarting with outputs restored by normal boot",esp_err_to_name(err));
    retained.magic=0;
    restart_guard=0x57414b45U;
    esp_restart();
}
void probe_standby_poll(i2c_master_dev_handle_t axp,probe_power_t power,bool busy)
{
    uint32_t now=now_ms(),last;
    bool battery=power.valid && !power.external_power && !power.charging;
    portENTER_CRITICAL(&lock);
    standby_action_t action=standby_step(now,&last_activity,battery,busy);last=last_activity;
    portEXIT_CRITICAL(&lock);
    if (action==STANDBY_ACTIVE) return;
    /* All owners acknowledge at their loop boundaries; never suspend a task
       in the middle of I2C, PDM or controller state updates. */
    portENTER_CRITICAL(&lock);requested=true;ready=0;failed=false;portEXIT_CRITICAL(&lock);
    uint32_t start=now_ms();bool complete=false,bad=false;
    do {
        portENTER_CRITICAL(&lock);complete=ready==7;bad=failed;portEXIT_CRITICAL(&lock);
        if (complete || bad) break;
        vTaskDelay(pdMS_TO_TICKS(10));
    } while ((uint32_t)(now_ms()-start)<1500);
    portENTER_CRITICAL(&lock);uint32_t latest=last_activity;portEXIT_CRITICAL(&lock);
    bool pressed=!gpio_get_level(GPIO_NUM_37) || !gpio_get_level(GPIO_NUM_39);
    if (!complete || bad || latest!=last || pressed || !battery_only(axp)) {
        portENTER_CRITICAL(&lock);requested=false;last_activity=now_ms();portEXIT_CRITICAL(&lock);
        ESP_LOGW(TAG,"sleep cancelled: owners=%u failed=%u/activity/power changed",complete,bad);
        return;
    }
    if (action==STANDBY_SLEEP) {
        ESP_ERROR_CHECK(esp_sleep_disable_wakeup_source(ESP_SLEEP_WAKEUP_ALL));
        ESP_ERROR_CHECK(esp_sleep_enable_ext0_wakeup(GPIO_NUM_37,0));
    }
    esp_err_t err=esp_bluedroid_disable();
    if (err==ESP_OK) err=esp_bluedroid_deinit();
    if (err==ESP_OK) err=esp_bt_controller_disable();
    if (err==ESP_OK) err=esp_bt_controller_deinit();
    if (err!=ESP_OK) {restart_after_transition_error(err);return;}
    if (action==STANDBY_OFF) {restart_after_transition_error(power_off(axp));return;}
    err=probe_imu_sleep();
    uint8_t outputs=0,mic=0,verify=0;
    if (err==ESP_OK) err=read_reg(axp,0x12,&outputs);
    if (err==ESP_OK) err=read_reg(axp,0x90,&mic);
    if (err==ESP_OK) err=write_reg(axp,0x90,standby_mic_power(mic));
    if (err==ESP_OK) err=read_reg(axp,0x90,&verify);
    if (err==ESP_OK && verify!=standby_mic_power(mic)) err=ESP_ERR_INVALID_STATE;
    if (err==ESP_OK) err=write_reg(axp,0x12,standby_outputs(outputs));
    if (err==ESP_OK) err=read_reg(axp,0x12,&verify);
    if (err==ESP_OK && verify!=standby_outputs(outputs)) err=ESP_ERR_INVALID_STATE;
    /* Keep the shared boot strap/I2C pins released HIGH during RTC retention. */
    const gpio_num_t pins[]={GPIO_NUM_0,GPIO_NUM_26};
    for (unsigned i=0;err==ESP_OK && i<2;i++) {
        err=rtc_gpio_init(pins[i]);
        if (err==ESP_OK) err=rtc_gpio_set_direction(pins[i],RTC_GPIO_MODE_INPUT_ONLY);
        if (err==ESP_OK) err=rtc_gpio_pullup_en(pins[i]);
    }
    if (err!=ESP_OK) {restart_after_transition_error(err);return;}
    uint32_t idle=now_ms()-last;
    if (idle>=STANDBY_OFF_MS) {restart_after_transition_error(power_off(axp));return;}
    retained=standby_save(idle,probe_controller_fine_speed(),probe_controller_stats().gyro_enabled);
    ESP_ERROR_CHECK(esp_sleep_enable_timer_wakeup((uint64_t)retained.sleep_ms*1000));
    ESP_LOGI(TAG,"deep sleep entered; remaining to shutdown=%lums; wake A (GPIO37)",(unsigned long)retained.sleep_ms);
    esp_deep_sleep_start();
}
