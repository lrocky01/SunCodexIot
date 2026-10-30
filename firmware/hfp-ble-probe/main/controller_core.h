#pragma once
#include <stdbool.h>
#include <stdint.h>

enum { CTRL_A_CLICK=1, CTRL_A_HOLD=2, CTRL_A_UP=4,
       CTRL_B_CLICK=8, CTRL_B_DOUBLE=16, CTRL_B_HOLD=32 };
typedef struct { bool down, long_sent; unsigned stable; uint64_t pressed_at; } ctrl_button_t;
typedef struct {
    ctrl_button_t a, b;
    bool b_pending, b_second;
    uint64_t b_released_at;
} ctrl_buttons_t;
unsigned ctrl_buttons_step(ctrl_buttons_t *s, bool a, bool b, uint64_t now);
int8_t ctrl_axis(uint16_t raw, uint16_t center);
typedef struct {
    bool ready;
    unsigned samples;
    float first[3], sum[3], filtered[3], roll, pitch;
} ctrl_tilt_t;
void ctrl_tilt_reset(ctrl_tilt_t *s);
bool ctrl_tilt_step(ctrl_tilt_t *s, const float gravity[3], int8_t *x, int8_t *y);
int8_t ctrl_tilt_speed_command(int8_t value, unsigned speed_percent);
