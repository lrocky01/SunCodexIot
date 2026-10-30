#include "audio_core.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static void test_tone_frequency_and_chunk_continuity(void)
{
    uint8_t whole[32000], pieces[32000];
    for (unsigned rate = 8000; rate <= 16000; rate *= 2) {
        uint32_t a = 0, b = 0;
        size_t size = rate * 2;
        assert(pcm_tone_write(whole, size, rate, &a) == size);
        for (size_t offset = 0; offset < size; ) {
            size_t chunk = 2 * (offset % 37 + 1);
            if (chunk > size - offset) chunk = size - offset;
            assert(pcm_tone_write(pieces + offset, chunk, rate, &b) == chunk);
            offset += chunk;
        }
        assert(memcmp(whole, pieces, size) == 0);
        assert(a == b);
        int crossings = 0;
        int16_t previous = 0;
        for (size_t i = 0; i < size; i += 2) {
            int16_t sample;
            memcpy(&sample, whole + i, 2);
            assert(sample >= -6000 && sample <= 6000);
            if (previous <= 0 && sample > 0) crossings++;
            previous = sample;
        }
        assert(crossings == 1000); /* Exactly 1kHz at both negotiated PCM rates. */
    }
    uint32_t phase = 0;
    uint8_t unaligned[8];
    memset(unaligned, 0xff, sizeof(unaligned));
    assert(pcm_tone_write(unaligned + 1, 5, 16000, &phase) == 4);
    assert(unaligned[0] == 0xff && unaligned[5] == 0 && unaligned[6] == 0xff);
    assert(pcm_tone_write(unaligned, sizeof(unaligned), 44100, &phase) == 0);
    for (size_t i = 0; i < sizeof(unaligned); i++) assert(unaligned[i] == 0);
}

static void test_ring_wrap_and_capacity(void)
{
    pcm_ring_t ring = {0};
    int16_t values[PCM_RING_SAMPLES + 3];
    uint8_t bytes[PCM_RING_SAMPLES * 2];
    for (unsigned i = 0; i < PCM_RING_SAMPLES + 3; i++) values[i] = (int16_t)(i * 7);
    assert(pcm_ring_write(&ring, values, PCM_RING_SAMPLES + 3) == PCM_RING_SAMPLES);
    assert(pcm_ring_read(&ring, bytes, 3000) == 3000);
    assert(memcmp(bytes, values, 6000) == 0);
    assert(pcm_ring_write(&ring, values, 3000) == 3000);
    assert(pcm_ring_read(&ring, bytes, PCM_RING_SAMPLES) == PCM_RING_SAMPLES);
    assert(memcmp(bytes, values + 3000, (PCM_RING_SAMPLES - 3000) * 2) == 0);
    assert(memcmp(bytes + (PCM_RING_SAMPLES - 3000) * 2, values, 6000) == 0);
    assert(pcm_ring_read(&ring, bytes, 1) == 0);
    pcm_ring_write(&ring, values, 42);
    pcm_ring_clear(&ring);
    assert(pcm_ring_read(&ring, bytes, 42) == 0); /* Muting must discard queued speech. */
}

static void test_chunk_independent_resampling(void)
{
    int16_t input[1001], whole[1001], pieces[1001];
    for (unsigned i = 0; i < 1001; i++) input[i] = (int16_t)((i * 317) % 16000 - 8000);
    for (unsigned rate = 8000; rate <= 16000; rate *= 2) {
        pcm_filter_t a = {0}, b = {0};
        size_t n = pcm_filter_process(&a, input, 1001, whole, rate);
        size_t m = 0;
        for (unsigned i = 0; i < 1001; ) {
            size_t count = i % 17 + 1;
            if (count > 1001 - i) count = 1001 - i;
            m += pcm_filter_process(&b, input + i, count, pieces + m, rate);
            i += count;
        }
        assert(n == m);
        assert(n == (rate == 8000 ? 500 : 1001));
        assert(memcmp(whole, pieces, n * 2) == 0);
    }
}

static void test_gain_clipping_and_reset(void)
{
    pcm_filter_t filter = {0};
    int16_t input[] = {INT16_MAX, INT16_MIN}, output[2];
    assert(pcm_filter_process(&filter, input, 2, output, 16000) == 2);
    assert(output[0] == INT16_MAX && output[1] == INT16_MIN);
    pcm_filter_reset(&filter);
    int16_t zero[2] = {0};
    assert(pcm_filter_process(&filter, zero, 2, output, 16000) == 2);
    assert(output[0] == 0 && output[1] == 0);
    assert(pcm_filter_process(&filter, zero, 2, output, 44100) == 0);
}

int main(void)
{
    test_tone_frequency_and_chunk_continuity();
    test_ring_wrap_and_capacity();
    test_chunk_independent_resampling();
    test_gain_clipping_and_reset();
    puts("PASS: 1kHz tone at 8k/16k, chunk continuity/bounds, ring/mute, resampling, clipping/reset");
    return 0;
}
