#include "DSP.h"
#include <math.h>
#include <stdlib.h>

typedef struct { float left, right; } Frame;
typedef struct { Frame i1, i2; } Filter;

struct BridgeDSP {
    double rate;
    Frame *history;
    unsigned capacity, cursor;
    Filter low[2], high;
    float gain, targetGain, bassMix, monoMix, highMix, cutoff, lowG, highG, slew;
    float limiter, limiterRelease;
    unsigned oldDelay, newDelay, pendingDelay, fade, fadeLength;
    BridgeSettings target;
};

static float clamp(float value, float lo, float hi) {
    return fminf(hi, fmaxf(lo, value));
}

BridgeDSP *BridgeDSPCreate(double rate) {
    if (!isfinite(rate) || rate < 8000 || rate > 384000) return NULL;
    BridgeDSP *dsp = calloc(1, sizeof(*dsp));
    if (!dsp) return NULL;
    dsp->rate = rate;
    dsp->capacity = (unsigned)round(rate * BridgeMaxDelayMS / 1000) + 2;
    dsp->history = calloc(dsp->capacity, sizeof(Frame));
    if (!dsp->history) {
        free(dsp);
        return NULL;
    }
    dsp->cutoff = 100;
    dsp->lowG = tanf((float)(M_PI * 100 / rate));
    dsp->highG = tanf((float)(M_PI * 35 / rate));
    dsp->slew = 1 - expf((float)(-1 / (.025 * rate)));
    dsp->limiter = 1;
    dsp->limiterRelease = 1 - expf((float)(-1 / (.080 * rate)));
    dsp->fadeLength = (unsigned)(rate * .045);
    dsp->target.cutoff = 100;
    return dsp;
}

void BridgeDSPDestroy(BridgeDSP *dsp) {
    if (!dsp) return;
    free(dsp->history);
    free(dsp);
}

void BridgeDSPConfigure(BridgeDSP *dsp, BridgeSettings settings) {
    settings.gain = clamp(settings.gain, 0, 1);
    settings.cutoff = clamp(settings.cutoff, BridgeMinimumCutoffHz, BridgeMaximumCutoffHz);
    float boost = settings.bass ? clamp(settings.boostDB, 0, 6) : 0;
    dsp->targetGain = settings.gain * exp2f(boost / 6.0206f);
    dsp->target = settings;
    dsp->pendingDelay = (unsigned)round(dsp->rate * clamp(settings.delayMS, 0, BridgeMaxDelayMS) / 1000);
}

// Topology-preserving state-variable filter, Butterworth damping.
static float filterSample(float input, float g, float a, float *i1, float *i2, bool high) {
    float v1 = a * (*i1 + g * (input - *i2));
    float v2 = *i2 + g * v1;
    *i1 = 2 * v1 - *i1;
    *i2 = 2 * v2 - *i2;
    return high ? input - 1.41421356f * v1 - v2 : v2;
}

static Frame filter(Filter *state, Frame x, float g, bool high) {
    float a = 1 / (1 + g * (g + 1.41421356f));
    return (Frame){
        filterSample(x.left, g, a, &state->i1.left, &state->i2.left, high),
        filterSample(x.right, g, a, &state->i1.right, &state->i2.right, high)
    };
}

static Frame mix(Frame a, Frame b, float weight) {
    return (Frame){a.left + (b.left - a.left) * weight, a.right + (b.right - a.right) * weight};
}

static Frame delayed(BridgeDSP *dsp, unsigned frames) {
    return dsp->history[(dsp->cursor + dsp->capacity - frames) % dsp->capacity];
}

void BridgeDSPProcess(BridgeDSP *dsp, float *left, float *right) {
    BridgeSettings s = dsp->target;
    float k = dsp->slew;
    dsp->gain += k * (dsp->targetGain - dsp->gain);
    dsp->bassMix += k * ((float)s.bass - dsp->bassMix);
    dsp->monoMix += k * ((float)s.mono - dsp->monoMix);
    dsp->highMix += k * ((float)s.subsonic - dsp->highMix);
    if (fabsf(s.cutoff - dsp->cutoff) > .005f) {
        dsp->cutoff += k * (s.cutoff - dsp->cutoff);
        dsp->lowG = tanf((float)(M_PI * dsp->cutoff / dsp->rate));
    }

    Frame x = {*left, *right};
    Frame low = filter(&dsp->low[0], x, dsp->lowG, false);
    low = filter(&dsp->low[1], low, dsp->lowG, false);
    Frame protected = filter(&dsp->high, low, dsp->highG, true);
    x = mix(x, mix(low, protected, dsp->highMix), dsp->bassMix);
    float mono = .5f * (x.left + x.right);
    dsp->history[dsp->cursor] = mix(x, (Frame){mono, mono}, dsp->monoMix);

    if (dsp->fade == 0 && dsp->newDelay != dsp->pendingDelay) {
        dsp->oldDelay = dsp->newDelay;
        dsp->newDelay = dsp->pendingDelay;
        dsp->fade = dsp->fadeLength;
    }
    x = delayed(dsp, dsp->newDelay);
    if (dsp->fade) {
        x = mix(x, delayed(dsp, dsp->oldDelay), (float)dsp->fade / dsp->fadeLength);
        --dsp->fade;
    }
    dsp->cursor = (dsp->cursor + 1) % dsp->capacity;
    if (s.bass || dsp->gain > 1 || dsp->limiter < .9999f) {
        float peak = fmaxf(fabsf(x.left), fabsf(x.right)) * dsp->gain;
        float allowed = peak > .95f ? .95f / peak : 1;
        dsp->limiter = fminf(allowed, dsp->limiter + dsp->limiterRelease * (1 - dsp->limiter));
    }
    float gain = dsp->gain * dsp->limiter;
    *left = clamp(x.left * gain, -1, 1);
    *right = clamp(x.right * gain, -1, 1);
}
