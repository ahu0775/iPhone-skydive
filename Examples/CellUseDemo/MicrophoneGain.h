// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
#pragma once
#include <stdint.h>
#include <stddef.h>

// Mono signed PCM, 48 kHz. No locks, allocation or preferences in the audio callback.
static inline int32_t skyMicPercent(int32_t value) {
    return value >= 50 && value <= 300 ? value : 100;
}

static inline float skyMicSample(float sample, float gain) {
    if (gain <= 1.f) return sample * gain;
    float x = sample < 0.f ? -sample : sample;
    float y = x * gain;
    // Smooth the top quarter of the range. Keep the original peaks intact,
    // preserve sign and never let conversion to signed 16-bit PCM wrap.
    if (y > 24576.f) {
        const float over = y - 24576.f;
        y = 24576.f + 8192.f * over / (8192.f + over);
        if (y < x) y = x;
    }
    if (sample < 0.f) return y >= 32768.f ? -32768.f : -y;
    return y >= 32767.f ? 32767.f : y;
}

static inline void skyMicApply(int16_t *pcm, size_t count, int32_t percent, float *previous) {
    if (!count) return;
    float target = (float)skyMicPercent(percent) / 100.f;
    float start = *previous > 0.f ? *previous : target;
    *previous = target;
    if (target == 1.f && start == target) return;
    // Ramp only on a live change. A new capture starts at the saved gain.
    float delta = (target - start) / (float)count;
    for (size_t i = 0; i < count; ++i) {
        float gain = (i+1 == count) ? target : start + delta * (float)(i+1);
        pcm[i] = (int16_t)skyMicSample((float)pcm[i], gain);
    }
}
