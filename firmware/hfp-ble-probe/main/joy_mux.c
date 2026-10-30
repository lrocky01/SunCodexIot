#include "probe.h"
#include "standby.h"
#include "driver/gpio.h"
#include "driver/i2c_master.h"
#include "esp_log.h"
#include "esp_rom_sys.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

static i2c_master_bus_handle_t bus;
static i2c_master_dev_handle_t device;
static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static probe_joy_stats_t stats;
static const char *TAG = "joy_mux";

probe_joy_stats_t probe_joy_stats(void)
{
    portENTER_CRITICAL(&lock);
    probe_joy_stats_t copy = stats;
    portEXIT_CRITICAL(&lock);
    return copy;
}

static void remove_bus(void)
{
    if (device) { i2c_master_bus_rm_device(device); device = NULL; }
    if (bus) { i2c_del_master_bus(bus); bus = NULL; }
}

/* Never drive SDA high during bus recovery. Finish with STOP and released SDA. */
static esp_err_t release_bus(void)
{
    gpio_reset_pin(GPIO_NUM_0);
    gpio_reset_pin(GPIO_NUM_26);
    gpio_config_t pins = {
        .pin_bit_mask = (1ULL << 0) | (1ULL << 26),
        .mode = GPIO_MODE_INPUT_OUTPUT_OD, .pull_up_en = GPIO_PULLUP_ENABLE,
    };
    gpio_config(&pins);
    gpio_set_level(GPIO_NUM_0, 1);
    gpio_set_level(GPIO_NUM_26, 1);
    esp_rom_delay_us(100);
    if (!gpio_get_level(GPIO_NUM_26)) return ESP_ERR_TIMEOUT;
    for (unsigned i = 0; i < 9 && !gpio_get_level(GPIO_NUM_0); i++) {
        gpio_set_level(GPIO_NUM_26, 0); esp_rom_delay_us(10);
        gpio_set_level(GPIO_NUM_26, 1); esp_rom_delay_us(100);
        if (!gpio_get_level(GPIO_NUM_26)) return ESP_ERR_TIMEOUT;
    }
    gpio_set_level(GPIO_NUM_26, 0);
    gpio_set_level(GPIO_NUM_0, 0); esp_rom_delay_us(10);
    gpio_set_level(GPIO_NUM_26, 1); esp_rom_delay_us(100);
    gpio_set_level(GPIO_NUM_0, 1); esp_rom_delay_us(100);
    return gpio_get_level(GPIO_NUM_0) && gpio_get_level(GPIO_NUM_26) ? ESP_OK : ESP_ERR_INVALID_STATE;
}

static esp_err_t add_bus(void)
{
    esp_err_t err = release_bus();
    if (err != ESP_OK) return err;
    i2c_master_bus_config_t config = {
        .i2c_port = I2C_NUM_1, .sda_io_num = 0, .scl_io_num = 26,
        .clk_source = I2C_CLK_SRC_DEFAULT, .glitch_ignore_cnt = 7,
        .flags.enable_internal_pullup = true,
    };
    err = i2c_new_master_bus(&config, &bus);
    if (err != ESP_OK) return err;
    i2c_device_config_t dev = {
        .dev_addr_length = I2C_ADDR_BIT_LEN_7, .device_address = 0x54, .scl_speed_hz = 100000,
    };
    err = i2c_master_bus_add_device(bus, &dev, &device);
    if (err == ESP_OK) err = i2c_master_probe(bus, 0x54, 20);
    if (err != ESP_OK) remove_bus();
    return err;
}

esp_err_t probe_joy_resume(void)
{
    remove_bus();
    esp_err_t err = ESP_FAIL;
    for (unsigned i = 0; i < 3; i++) {
        err = add_bus();
        if (err == ESP_OK) break;
        vTaskDelay(pdMS_TO_TICKS(20));
    }
    portENTER_CRITICAL(&lock);
    stats.paused = false;
    stats.ready = err == ESP_OK;
    stats.fault = err != ESP_OK;
    if (err == ESP_OK) stats.resumes++;
    else stats.errors++;
    portEXIT_CRITICAL(&lock);
    ESP_LOGI(TAG, "CONTROL restore=%s SDA=%d SCL=%d resumes=%lu", esp_err_to_name(err),
        gpio_get_level(GPIO_NUM_0), gpio_get_level(GPIO_NUM_26), (unsigned long)probe_joy_stats().resumes);
    return err;
}

esp_err_t probe_joy_init(void) { return probe_joy_resume(); }

esp_err_t probe_joy_sleep(void)
{
    /* Called by the capture owner after its final synchronous poll. Unlike PDM
       parking, sleep releases BOTH lines so no pull-up is loaded for 50 minutes. */
    remove_bus();
    esp_err_t err=release_bus();
    portENTER_CRITICAL(&lock);stats.paused=true;stats.ready=false;portEXIT_CRITICAL(&lock);
    return err;
}

esp_err_t probe_joy_pause(void)
{
    if (!device || !probe_joy_stats().ready) return ESP_ERR_INVALID_STATE;
    /* Owner has completed every synchronous transaction, including its STOP. */
    remove_bus();
    esp_err_t err = release_bus();
    if (err != ESP_OK) return err;
    gpio_set_level(GPIO_NUM_26, 0);
    esp_rom_delay_us(100);
    /* Check SDA released with SCL parked LOW; no new I2C START/address is possible.
     * Keep this open-drain until the check succeeds; never force a stuck SDA high. */
    for (unsigned i = 0; i < 100; i++) {
        if (!gpio_get_level(GPIO_NUM_0) || gpio_get_level(GPIO_NUM_26)) return ESP_ERR_INVALID_STATE;
        esp_rom_delay_us(10);
    }
    portENTER_CRITICAL(&lock);
    stats.paused = true; stats.ready = false;
    portEXIT_CRITICAL(&lock);
    ESP_LOGI(TAG, "PREPARE SDA released; SCL parked LOW; JoyC transactions paused at poll=%lu",
        (unsigned long)probe_joy_stats().polls);
    return ESP_OK;
}

static esp_err_t read_reg(uint8_t reg, uint8_t *data, size_t count)
{
    /* Official STM32 fills its response on STOP, so do not use repeated START. */
    esp_err_t err = i2c_master_transmit(device, &reg, 1, 20);
    if (err != ESP_OK) return err;
    esp_rom_delay_us(100);
    return i2c_master_receive(device, data, count, 20);
}

void probe_joy_poll(void)
{
    if (!device || !probe_joy_stats().ready) return;
    uint8_t x[2], y[2], button;
    /* Raw 12-bit ADC avoids the HAT's stored position calibration offsets.
     * Centering is performed in RAM; no calibration register is written. */
    esp_err_t err = read_reg(0x00, x, 2);
    if (err == ESP_OK) err = read_reg(0x02, y, 2);
    if (err == ESP_OK) err = read_reg(0x30, &button, 1);
    portENTER_CRITICAL(&lock);
    if (err == ESP_OK) {
        stats.x = (int16_t)(x[0] | (x[1] << 8));
        stats.y = (int16_t)(y[0] | (y[1] << 8));
        stats.button = button;
        stats.polls++;
    } else { stats.errors++; stats.ready = false; stats.fault = true; }
    portEXIT_CRITICAL(&lock);
    if (err != ESP_OK) {
        ESP_LOGW(TAG, "read failed: %s; recovering", esp_err_to_name(err));
        probe_joy_resume();
    }
}
