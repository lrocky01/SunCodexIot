#pragma once
#include <stdbool.h>
#include <stdint.h>

#define STANDBY_IDLE_MS 600000U
#define STANDBY_OFF_MS 3600000U
typedef enum { STANDBY_ACTIVE, STANDBY_SLEEP, STANDBY_OFF } standby_action_t;
typedef struct {
    uint32_t magic, idle_ms, sleep_ms, fine_speed, gyro, checksum;
} standby_retained_t;

standby_action_t standby_action(uint32_t now, uint32_t last, bool battery, bool busy);
standby_action_t standby_step(uint32_t now,uint32_t *last,bool battery,bool busy);
standby_retained_t standby_save(uint32_t idle_ms, unsigned speed, bool gyro);
bool standby_saved_valid(const standby_retained_t *saved);
/* The complete wake press is consumed, including its release. */
bool standby_consume_wake(bool *guard, bool a_down, bool b_down);
uint8_t standby_outputs(uint8_t outputs);
uint8_t standby_mic_power(uint8_t control);
