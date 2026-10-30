#pragma once
#include "driver/i2c_master.h"
#include "power_core.h"

enum { STANDBY_MONITOR=1, STANDBY_CAPTURE=2, STANDBY_AUDIO=4 };
void probe_standby_boot(void);
void probe_standby_restore_controller(void);
void probe_standby_activity(void);
bool probe_standby_requested(void);
bool probe_standby_gate(unsigned owner);
void probe_standby_capture_ready(bool ok);
bool probe_standby_consume_buttons(bool a,bool b);
/* Only display_task calls this, after its previous DMA/I2C work has finished. */
void probe_standby_poll(i2c_master_dev_handle_t axp,probe_power_t power,bool busy);
esp_err_t probe_joy_sleep(void);
esp_err_t probe_imu_sleep(void);
