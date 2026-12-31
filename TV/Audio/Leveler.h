#pragma once
#include <AudioToolbox/AudioToolbox.h>
#include <math.h>
#include <stdbool.h>

// One envelope per playback tap. All channels share the same gain to preserve
// stereo balance. No allocation, locks or extra frames of delay on the render thread.
typedef struct {
    float sampleRate;
    float gain;
    float hold;
    float age;
} TVLeveler;

static inline void TVLevelReset(TVLeveler *s, float sampleRate) {
    *s = (TVLeveler){ .sampleRate = sampleRate, .gain = 1 };
}

// Float PCM, either planar or interleaved. Each window looks ahead only within
// the buffer already handed to the player. Quiet gaps never increase the gain.
static inline void TVLevelProcess(TVLeveler *s, AudioBufferList *list, size_t frames) {
    if (!(s->sampleRate >= 8000 && s->sampleRate <= 384000) || !frames) return;
    unsigned channels = 0;
    for (unsigned b = 0; b < list->mNumberBuffers; b++) {
        AudioBuffer buf = list->mBuffers[b];
        if (!buf.mData || !buf.mNumberChannels ||
            frames > buf.mDataByteSize / sizeof(float) / buf.mNumberChannels) return;
        channels += buf.mNumberChannels;
    }
    if (!channels) return;
    const size_t window = (size_t)(s->sampleRate * 0.01f);
    for (size_t start = 0; start < frames; start += window) {
        size_t count = frames - start < window ? frames - start : window;
        float power = 0;
        for (unsigned b = 0; b < list->mNumberBuffers; b++) {
            AudioBuffer buf = list->mBuffers[b];
            float *x = (float *)buf.mData + start * buf.mNumberChannels;
            for (size_t i = 0; i < count * buf.mNumberChannels; i++) power += x[i] * x[i];
        }
        float rms = sqrtf(power / (count * channels));
        float dt = count / s->sampleRate;
        float next = s->gain;
        s->hold = fmaxf(0, s->hold - dt);
        if (rms > 0.0063f && isfinite(rms)) {
            // Aim for -18 dBFS RMS. Limit boost to +10 dB and taper it
            // between -44 and -34 dBFS to avoid lifting room noise.
            float target = fminf(3.1623f, fmaxf(0.16f, 0.126f / rms));
            if (rms < 0.02f) target = 1 + (target - 1) * (rms - 0.0063f) / 0.0137f;
            if (target < s->gain) {
                // Attenuate an already loud opening before the first audible sample.
                if (s->age == 0) s->gain = target;
                next = target + (s->gain - target) * expf(-dt / 0.008f);
                s->hold = 0.25f;
            } else if (s->hold == 0 && rms >= 0.01f) {
                float release = s->age < 0.35f ? 0.14f : 1.6f;
                next = target + (s->gain - target) * expf(-dt / release);
            }
            s->age += dt;
        }
        float step = (next - s->gain) / count;
        for (size_t i = 0; i < count; i++) {
            float gain = s->gain + step * (i + 1);
            float peak = 0;
            for (unsigned b = 0; b < list->mNumberBuffers; b++) {
                AudioBuffer buf = list->mBuffers[b];
                float *x = (float *)buf.mData + (start + i) * buf.mNumberChannels;
                for (unsigned c = 0; c < buf.mNumberChannels; c++) peak = fmaxf(peak, fabsf(x[c]));
            }
            // Linked soft knee for short transients, with headroom for the output stage.
            float over = peak * gain - 0.75f;
            if (over > 0) gain = (0.75f + 0.14f * over / (0.14f + over)) / peak;
            for (unsigned b = 0; b < list->mNumberBuffers; b++) {
                AudioBuffer buf = list->mBuffers[b];
                float *x = (float *)buf.mData + (start + i) * buf.mNumberChannels;
                for (unsigned c = 0; c < buf.mNumberChannels; c++) x[c] *= gain;
            }
        }
        s->gain = next;
    }
}
