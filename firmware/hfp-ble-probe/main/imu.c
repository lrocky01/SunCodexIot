#include "probe.h"
#include "standby.h"
#include "driver/i2c_master.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "esp_log.h"
#include <math.h>

static i2c_master_dev_handle_t device;
static esp_err_t write_reg(uint8_t reg, uint8_t value)
{
    uint8_t data[] = {reg, value};
    return i2c_master_transmit(device, data, 2, 20);
}
esp_err_t probe_imu_sleep(void)
{
    if (!device) return ESP_OK;
    uint8_t reg=0x6b,value=0;
    esp_err_t err=write_reg(reg,0x41);
    if (err==ESP_OK) err=i2c_master_transmit_receive(device,&reg,1,&value,1,20);
    return err!=ESP_OK?err:(value==0x41?ESP_OK:ESP_ERR_INVALID_STATE);
}
esp_err_t probe_imu_init(void)
{
    i2c_master_bus_handle_t bus;
    esp_err_t err = i2c_master_get_bus_handle(I2C_NUM_0, &bus);
    if (err != ESP_OK) return err;
    i2c_device_config_t config = { .dev_addr_length = I2C_ADDR_BIT_LEN_7,
        .device_address = 0x68, .scl_speed_hz = 100000 };
    err = i2c_master_bus_add_device(bus, &config, &device);
    if (err != ESP_OK) return err;
    uint8_t reg = 0x75, who = 0;
    err = i2c_master_transmit_receive(device, &reg, 1, &who, 1, 20);
    if (err != ESP_OK || who != 0x19) {
        ESP_LOGW("imu", "MPU6886 unavailable: err=%s who=0x%02x", esp_err_to_name(err), who);
        i2c_master_bus_rm_device(device); device = NULL; return ESP_ERR_NOT_FOUND;
    }
    err = write_reg(0x6b, 0x80); vTaskDelay(pdMS_TO_TICKS(20));
    if (err == ESP_OK) err = write_reg(0x6b, 0x01);
    vTaskDelay(pdMS_TO_TICKS(20));
    if (err == ESP_OK) err = write_reg(0x1b, 0x00); /* +/-250 dps, 131 LSB/dps. */
    if (err == ESP_OK) err = write_reg(0x1c, 0x10); /* +/-8g; gravity direction only. */
    if (err == ESP_OK) err = write_reg(0x1a, 0x03);
    if (err == ESP_OK) err = write_reg(0x19, 19); /* 50Hz. */
    if (err == ESP_OK) err = write_reg(0x38, 0x00);
    vTaskDelay(pdMS_TO_TICKS(100));
    ESP_LOGI("imu", "MPU6886 who=0x%02x internal SDA21/SCL22 gyro250dps: %s", who, esp_err_to_name(err));
    return err;
}
esp_err_t probe_imu_read(float gyro[3], float gravity[3])
{
    if (!device) return ESP_ERR_INVALID_STATE;
    uint8_t reg = 0x3b, data[14];
    esp_err_t err = i2c_master_transmit_receive(device, &reg, 1, data, sizeof(data), 10);
    if (err != ESP_OK) return err;
    float norm = 0;
    for (unsigned i = 0; i < 3; i++) {
        gravity[i] = (int16_t)((data[2*i] << 8) | data[2*i+1]);
        gyro[i] = (int16_t)((data[8+2*i] << 8) | data[9+2*i]) / 131.0f;
        norm += gravity[i]*gravity[i];
    }
    norm = sqrtf(norm);
    if (norm < 1000) return ESP_ERR_INVALID_STATE;
    for (unsigned i = 0; i < 3; i++) gravity[i] /= norm;
    return ESP_OK;
}
