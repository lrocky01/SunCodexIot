#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    bool valid;
    uint8_t last[20];
    int64_t sent_us;
} input_tx_t;

/* Apply the existing Mac dead zones to a wire copy, not the physical axes. */
void input_tx_normalize(uint8_t value[20]);
bool input_tx_due(const input_tx_t *state,const uint8_t value[20],int64_t now_us,
                  uint16_t interval_units,bool sco,bool speaking);
void input_tx_sent(input_tx_t *state,const uint8_t value[20],int64_t now_us);
