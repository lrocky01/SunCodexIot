#include "audio_core.h"
#include <string.h>

size_t pcm_tone_write(uint8_t *bytes, size_t size, unsigned rate, uint32_t *phase)
{
    static const int16_t wave[16] = {
        0, 2296, 4243, 5543, 6000, 5543, 4243, 2296,
        0, -2296, -4243, -5543, -6000, -5543, -4243, -2296
    };
    memset(bytes, 0, size);
    if (rate != 8000 && rate != 16000) return 0;
    unsigned step = rate == 8000 ? 2 : 1;
    for (size_t i = 0; i + 1 < size; i += 2) {
        int16_t sample = wave[*phase & 15];
        *phase = (*phase + step) & 15;
        memcpy(bytes + i, &sample, sizeof(sample));
    }
    return size & ~(size_t)1;
}

void pcm_ring_clear(pcm_ring_t *ring)
{
    ring->head = ring->tail = ring->count = 0;
}

size_t pcm_ring_write(pcm_ring_t *ring, const int16_t *samples, size_t count)
{
    size_t written = 0;
    while (written < count && ring->count < PCM_RING_SAMPLES) {
        ring->samples[ring->head] = samples[written++];
        ring->head = (ring->head + 1) % PCM_RING_SAMPLES;
        ring->count++;
    }
    return written;
}

size_t pcm_ring_read(pcm_ring_t *ring, uint8_t *bytes, size_t samples)
{
    size_t read = 0;
    while (read < samples && ring->count) {
        memcpy(bytes + 2 * read++, &ring->samples[ring->tail], sizeof(int16_t));
        ring->tail = (ring->tail + 1) % PCM_RING_SAMPLES;
        ring->count--;
    }
    return read;
}

void pcm_filter_reset(pcm_filter_t *filter)
{
    memset(filter, 0, sizeof(*filter));
}

static int16_t filter_sample(pcm_filter_t *filter, int16_t value)
{
    int32_t filtered = (int32_t)value - filter->previous_input
                     + (int32_t)((int64_t)filter->previous_output * 32604 / 32768);
    filter->previous_input = value;
    filter->previous_output = filtered;
    int32_t amplified = filtered * 3;
    if (amplified > INT16_MAX) amplified = INT16_MAX;
    if (amplified < INT16_MIN) amplified = INT16_MIN;
    return (int16_t)amplified;
}

size_t pcm_filter_process(pcm_filter_t *filter, const int16_t *input,
                          size_t count, int16_t *output, unsigned output_rate)
{
    if (output_rate != 8000 && output_rate != 16000) return 0;
    size_t written = 0;
    for (size_t i = 0; i < count; i++) {
        int16_t value = filter_sample(filter, input[i]);
        if (output_rate == 16000) {
            output[written++] = value;
        } else if (!filter->has_pending) {
            filter->pending = value;
            filter->has_pending = 1;
        } else {
            output[written++] = (int16_t)(((int32_t)filter->pending + value) / 2);
            filter->has_pending = 0;
        }
    }
    return written;
}
