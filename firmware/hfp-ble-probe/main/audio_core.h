#pragma once

#include <stddef.h>
#include <stdint.h>

#define PCM_RING_SAMPLES 4096
typedef struct {
    int16_t samples[PCM_RING_SAMPLES];
    size_t head, tail, count;
} pcm_ring_t;
typedef struct {
    int32_t previous_input, previous_output;
    int16_t pending;
    int has_pending;
} pcm_filter_t;

void pcm_ring_clear(pcm_ring_t *ring);
size_t pcm_ring_write(pcm_ring_t *ring, const int16_t *samples, size_t count);
size_t pcm_ring_read(pcm_ring_t *ring, uint8_t *bytes, size_t samples);
void pcm_filter_reset(pcm_filter_t *filter);
size_t pcm_tone_write(uint8_t *bytes, size_t size, unsigned rate, uint32_t *phase);
size_t pcm_filter_process(pcm_filter_t *filter, const int16_t *input,
                          size_t count, int16_t *output, unsigned output_rate);
