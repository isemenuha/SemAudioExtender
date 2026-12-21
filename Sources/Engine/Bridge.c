#include "Bridge.h"
#include "DSP.h"
#include <AudioToolbox/AudioToolbox.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum { ringSize = 65536, ringMask = ringSize - 1, taps = 24, phases = 128 };
typedef struct { float left, right, calibration; } Frame;

struct BridgeOutput {
    AudioUnit unit;
    BridgeDSP *dsp;
    bool initialized, started, primed;
    uint32_t channels, target;
    double ratio, position, integral, recoveryGain, renderRate;
    float heldPeak;
    float kernel[phases][taps];
    Frame frames[ringSize];
    _Atomic uint64_t write, read, callbacks, underruns, overruns, parameters;
    _Atomic uint32_t queuedFrames;
    _Atomic int32_t driftPPM;
    _Atomic float peak;
    _Atomic bool silenced;
    _Atomic float calibrationGain;
    _Atomic bool calibrationEnabled;
};

struct BridgeCapture {
    AudioDeviceID aggregate;
    AudioDeviceIOProcID proc;
    BridgeOutput *primary, *external;
    uint32_t channels;
    double rate;
    float toneMix;
    float *toneSamples;
    unsigned toneFrame, toneLength, tonePeriod;
    float toneSlew;
    float *calibrationSamples;
    unsigned calibrationLength, calibrationStarts[BridgeCalibrationPairs * 2];
    unsigned calibrationFrame, nextPulse;
    uint32_t calibrationID, currentCalibration;
    float calibrationMix, calibrationSlew;
    bool toneWasEnabled, started;
    _Atomic bool tone, signal;
    _Atomic uint32_t calibrationRequest;
    _Atomic uint64_t callbacks;
};

// A single lock-free word carries one complete settings revision.
enum { cutoffShift = 16, delayShift = 26, flagsShift = 36, boostShift = 39 };
_Static_assert(BridgeMaximumCutoffHz < (1 << (delayShift - cutoffShift)), "Cutoff fits in the snapshot");
_Static_assert(BridgeMaxDelayMS < (1 << (flagsShift - delayShift)), "Delay fits in the snapshot");

void BridgeOutputConfigure(BridgeOutput *o, BridgeSettings s) {
    uint64_t gain = (uint64_t)roundf(10000 * fminf(1, fmaxf(0, s.gain)));
    uint64_t cutoff = (uint64_t)roundf(fminf(BridgeMaximumCutoffHz, fmaxf(BridgeMinimumCutoffHz, s.cutoff)));
    uint64_t delay = (uint64_t)roundf(fminf(BridgeMaxDelayMS, fmaxf(0, s.delayMS)));
    uint64_t boost = (uint64_t)roundf(fminf(6, fmaxf(0, s.boostDB)));
    uint64_t flags = (uint64_t)s.bass | ((uint64_t)s.mono << 1) | ((uint64_t)s.subsonic << 2);
    atomic_store(&o->parameters, gain | (cutoff << cutoffShift) | (delay << delayShift) |
                 (flags << flagsShift) | (boost << boostShift));
}

void BridgeOutputSetCalibrationGain(BridgeOutput *o, float systemGain) {
    atomic_store_explicit(&o->calibrationGain, fminf(1, fmaxf(0, systemGain)), memory_order_relaxed);
}

static BridgeSettings settings(BridgeOutput *o) {
    uint64_t word = atomic_load(&o->parameters);
    uint64_t flags = word >> flagsShift;
    return (BridgeSettings){
        .gain = (float)(word & 65535) / 10000,
        .cutoff = (float)((word >> cutoffShift) & 1023),
        .delayMS = (float)((word >> delayShift) & 1023),
        .boostDB = (float)((word >> boostShift) & 7),
        .bass = flags & 1,
        .mono = (flags >> 1) & 1,
        .subsonic = (flags >> 2) & 1
    };
}

static void prepareKernel(BridgeOutput *o) {
    double cutoff = .92 / fmax(1.0, o->ratio);
    for (unsigned phase = 0; phase < phases; ++phase) {
        double sum = 0;
        for (unsigned i = 0; i < taps; ++i) {
            double x = (int)i - (taps / 2 - 1) - (double)phase / phases;
            double window = .42 + .5 * cos(M_PI * x / (taps / 2))
                                + .08 * cos(2 * M_PI * x / (taps / 2));
            double sinc = fabs(x) < 1e-8 ? cutoff : sin(M_PI * cutoff * x) / (M_PI * x);
            o->kernel[phase][i] = (float)(window * sinc);
            sum += window * sinc;
        }
        for (unsigned i = 0; i < taps; ++i) o->kernel[phase][i] /= (float)sum;
    }
}

static Frame resample(BridgeOutput *o, bool includeCalibration) {
    uint64_t whole = (uint64_t)o->position;
    unsigned phase = (unsigned)((o->position - (double)whole) * phases);
    uint64_t first = whole - (taps / 2 - 1);
    Frame result = {0};
    for (unsigned i = 0; i < taps; ++i) {
        Frame x = o->frames[(first + i) & ringMask];
        result.left += o->kernel[phase][i] * x.left;
        result.right += o->kernel[phase][i] * x.right;
        if (includeCalibration) result.calibration += o->kernel[phase][i] * x.calibration;
    }
    return result;
}

static OSStatus render(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                       UInt32 bus, UInt32 count, AudioBufferList *buffers) {
    (void)time; (void)bus;
    BridgeOutput *o = ref;
    if (!buffers) return noErr;
    for (UInt32 i = 0; i < buffers->mNumberBuffers; ++i) {
        if (buffers->mBuffers[i].mData)
            memset(buffers->mBuffers[i].mData, 0, buffers->mBuffers[i].mDataByteSize);
    }
    if (atomic_load_explicit(&o->silenced, memory_order_acquire)) {
        if (flags) *flags |= kAudioUnitRenderAction_OutputIsSilence;
        atomic_store_explicit(&o->peak, 0, memory_order_relaxed);
        return noErr;
    }
    if (buffers->mNumberBuffers != 1 || !buffers->mBuffers[0].mData ||
        buffers->mBuffers[0].mDataByteSize / sizeof(float) / o->channels < count) return noErr;
    atomic_fetch_add_explicit(&o->callbacks, 1, memory_order_relaxed);
    float *out = buffers->mBuffers[0].mData;
    uint64_t write = atomic_load_explicit(&o->write, memory_order_acquire);
    uint64_t read = atomic_load_explicit(&o->read, memory_order_relaxed);
    uint64_t fill = write - read;
    atomic_store_explicit(&o->queuedFrames, (uint32_t)fill, memory_order_relaxed);

    double desired = fmax(o->target, count * o->ratio * 2 + taps);
    if (!o->primed && fill >= desired) {
        o->position = (double)(write - (uint64_t)desired + taps / 2);
        o->primed = true;
        o->integral = 0;
    }
    if (o->primed && fill > desired * 2 + count * o->ratio) {
        // A stalled consumer exceeded its latency budget. Re-prime and report a discontinuity.
        atomic_fetch_add_explicit(&o->overruns, 1, memory_order_relaxed);
        atomic_store_explicit(&o->read, write - (uint64_t)desired, memory_order_release);
        o->primed = false;
    }

    double drift = 0;
    if (o->primed) {
        double error = ((double)fill - desired) / desired;
        o->integral = fmin(.0025, fmax(-.0025, o->integral + error * count * 2e-9));
        drift = fmin(.004, fmax(-.004, error * .001 + o->integral));
    }
    atomic_store_explicit(&o->driftPPM, (int32_t)(drift * 1e6), memory_order_relaxed);
    BridgeDSPConfigure(o->dsp, settings(o));
    float calibrationGain = atomic_load_explicit(&o->calibrationEnabled, memory_order_acquire)
        ? atomic_load_explicit(&o->calibrationGain, memory_order_relaxed) : 0;
    float peak = 0;
    for (UInt32 i = 0; i < count; ++i) {
        Frame x = {0};
        if (o->primed) {
            if (o->position + fmax(taps / 2, ceil(o->ratio * 1.004)) >= (double)write) {
                atomic_fetch_add_explicit(&o->underruns, 1, memory_order_relaxed);
                atomic_store_explicit(&o->read, write, memory_order_release);
                o->primed = false;
            } else {
                x = resample(o, calibrationGain > 0);
                o->position += o->ratio * (1 + drift);
            }
        }
        BridgeDSPProcess(o->dsp, &x.left, &x.right);
        // The capped test pulse bypasses the app's gain, filter and delay; program audio never does.
        if (x.calibration != 0) {
            float pulse = fminf(BridgeCalibrationPeak, fmaxf(-BridgeCalibrationPeak, x.calibration)) * calibrationGain;
            x.left = fminf(1, fmaxf(-1, x.left + pulse));
            x.right = fminf(1, fmaxf(-1, x.right + pulse));
        }
        o->recoveryGain += .002 * ((double)o->primed - o->recoveryGain);
        if (o->channels == 1) {
            out[i] = (float)(o->recoveryGain * .5 * (x.left + x.right));
            peak = fmaxf(peak, fabsf(out[i]));
        } else {
            out[i * 2] = (float)(o->recoveryGain * x.left);
            out[i * 2 + 1] = (float)(o->recoveryGain * x.right);
            peak = fmaxf(peak, fmaxf(fabsf(out[i * 2]), fabsf(out[i * 2 + 1])));
        }
    }
    // Let brief bass pulses remain visible between periodic UI updates.
    o->heldPeak = fmaxf(peak, o->heldPeak * expf((float)(-(double)count / o->renderRate)));
    atomic_store_explicit(&o->peak, o->heldPeak, memory_order_relaxed);
    if (o->primed)
        atomic_store_explicit(&o->read, (uint64_t)o->position - (taps / 2 - 1), memory_order_release);
    if (atomic_load_explicit(&o->silenced, memory_order_acquire)) {
        // Shutdown can begin while this block is being rendered.
        memset(out, 0, buffers->mBuffers[0].mDataByteSize);
        if (flags) *flags |= kAudioUnitRenderAction_OutputIsSilence;
        atomic_store_explicit(&o->peak, 0, memory_order_relaxed);
    }
    return noErr;
}

BridgeOutput *BridgeOutputCreate(AudioDeviceID device, double captureRate, OSStatus *error) {
    BridgeOutput *o = calloc(1, sizeof(*o));
    if (!o) {
        *error = -108;
        return NULL;
    }
    atomic_init(&o->silenced, false);
    atomic_init(&o->calibrationGain, 1);
    atomic_init(&o->calibrationEnabled, false);
    AudioComponentDescription kind = {
        .componentType = kAudioUnitType_Output, .componentSubType = kAudioUnitSubType_HALOutput,
        .componentManufacturer = kAudioUnitManufacturer_Apple
    };
    AudioComponent component = AudioComponentFindNext(NULL, &kind);
    *error = component ? AudioComponentInstanceNew(component, &o->unit) : kAudio_ParamError;
    if (*error) goto failure;
    UInt32 enabled = 1, disabled = 0;
    *error = AudioUnitSetProperty(o->unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output,
                                  0, &enabled, sizeof(enabled));
    if (*error) goto failure;
    *error = AudioUnitSetProperty(o->unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input,
                                  1, &disabled, sizeof(disabled));
    if (*error) goto failure;
    *error = AudioUnitSetProperty(o->unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                  0, &device, sizeof(device));
    if (*error) goto failure;
    AudioStreamBasicDescription hardware = {0};
    UInt32 length = sizeof(hardware);
    *error = AudioUnitGetProperty(o->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output,
                                  0, &hardware, &length);
    if (*error) goto failure;
    if (!hardware.mChannelsPerFrame || hardware.mSampleRate < 8000 || hardware.mSampleRate > 384000) {
        *error = kAudioUnitErr_FormatNotSupported;
        goto failure;
    }
    o->channels = hardware.mChannelsPerFrame == 1 ? 1 : 2;
    o->renderRate = hardware.mSampleRate;
    o->ratio = captureRate / hardware.mSampleRate;
    o->target = (uint32_t)ceil(captureRate * .035) + taps;
    o->dsp = BridgeDSPCreate(hardware.mSampleRate);
    if (!o->dsp) {
        *error = -108;
        goto failure;
    }
    prepareKernel(o);
    BridgeOutputConfigure(o, (BridgeSettings){.cutoff = 100});
    AudioStreamBasicDescription pcm = {
        .mSampleRate = hardware.mSampleRate, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagsNativeFloatPacked,
        .mBytesPerPacket = o->channels * sizeof(float), .mFramesPerPacket = 1,
        .mBytesPerFrame = o->channels * sizeof(float), .mChannelsPerFrame = o->channels, .mBitsPerChannel = 32
    };
    *error = AudioUnitSetProperty(o->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input,
                                  0, &pcm, sizeof(pcm));
    if (*error) goto failure;
    AURenderCallbackStruct callback = {render, o};
    *error = AudioUnitSetProperty(o->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input,
                                  0, &callback, sizeof(callback));
    if (*error) goto failure;
    *error = AudioUnitInitialize(o->unit);
    if (*error) goto failure;
    o->initialized = true;
    return o;
failure:
    BridgeOutputDestroy(o);
    return NULL;
}

OSStatus BridgeOutputStart(BridgeOutput *o) {
    OSStatus status = AudioOutputUnitStart(o->unit);
    o->started = status == noErr;
    return status;
}

void BridgeOutputSilence(BridgeOutput *o) {
    atomic_store_explicit(&o->silenced, true, memory_order_release);
}

bool BridgeOutputClose(BridgeOutput *o) {
    BridgeOutputSilence(o);
    if (!o->unit) return true;
    if (o->started && AudioOutputUnitStop(o->unit) == noErr) o->started = false;
    if (o->initialized && AudioUnitUninitialize(o->unit) == noErr) o->initialized = false;
    if (AudioComponentInstanceDispose(o->unit) != noErr) return false;
    o->unit = NULL;
    o->started = false;
    o->initialized = false;
    return true;
}

void BridgeOutputDestroy(BridgeOutput *o) {
    if (!o || !BridgeOutputClose(o)) return;
    BridgeDSPDestroy(o->dsp);
    free(o);
}

BridgeStats BridgeOutputStats(BridgeOutput *o) {
    return (BridgeStats){
        atomic_load(&o->callbacks), atomic_load(&o->underruns), atomic_load(&o->overruns),
        atomic_load(&o->queuedFrames), atomic_load(&o->driftPPM), atomic_load(&o->peak)
    };
}

typedef struct {
    BridgeOutput *output;
    uint64_t write;
    bool space;
} WriteBatch;

static WriteBatch beginWrite(BridgeOutput *o, unsigned count) {
    uint64_t write = atomic_load_explicit(&o->write, memory_order_relaxed);
    uint64_t read = atomic_load_explicit(&o->read, memory_order_acquire);
    bool space = count <= ringSize - (write - read);
    if (!space) atomic_fetch_add_explicit(&o->overruns, 1, memory_order_relaxed);
    return (WriteBatch){o, write, space};
}

static void endWrite(WriteBatch b, unsigned count) {
    if (b.space) atomic_store_explicit(&b.output->write, b.write + count, memory_order_release);
}

static double strikeEnvelope(double time, double attack, double decay) {
    if (time < attack) {
        double progress = time / attack;
        return progress * progress * (3 - 2 * progress);
    }
    return exp(-(time - attack) / decay);
}

static bool prepareTestTone(BridgeCapture *capture) {
    const double duration = .18;
    const double tail = .035;
    capture->toneLength = (unsigned)ceil(duration * capture->rate);
    capture->tonePeriod = (unsigned)round(1.1 * capture->rate);
    capture->toneSlew = (float)(1 - exp(-1 / (.006 * capture->rate)));
    capture->toneSamples = calloc(capture->toneLength, sizeof(float));
    if (!capture->toneSamples) return false;

    float peak = 0;
    for (unsigned frame = 0; frame < capture->toneLength; ++frame) {
        double time = frame / capture->rate;
        double phase = 2 * M_PI * time;
        double bass = strikeEnvelope(time, .012, .065) *
            (.105 * sin(phase * 108) + .050 * sin(phase * 72));
        double body = strikeEnvelope(time, .006, .043) * .056 * sin(phase * 920);
        double chime = strikeEnvelope(time, .005, .029) *
            (.090 * sin(phase * 1840) + .044 * sin(phase * 2730) + .023 * sin(phase * 3340));
        double fade = fmin(1.0, (duration - time) / tail);
        float sample = (float)((bass + body + chime) * fade * fade);
        capture->toneSamples[frame] = sample;
        peak = fmaxf(peak, fabsf(sample));
    }
    const float limit = .19f;
    if (peak > limit) {
        float scale = limit / peak;
        for (unsigned frame = 0; frame < capture->toneLength; ++frame) {
            capture->toneSamples[frame] *= scale;
        }
    }
    return true;
}

static bool prepareCalibration(BridgeCapture *capture) {
    capture->calibrationLength = (unsigned)ceil(BridgeCalibrationPulseLength() * capture->rate);
    capture->calibrationSamples = calloc(capture->calibrationLength, sizeof(float));
    if (!capture->calibrationSamples) return false;
    capture->calibrationSlew = (float)(1 - exp(-1 / (.025 * capture->rate)));
    for (unsigned i = 0; i < capture->calibrationLength; ++i)
        capture->calibrationSamples[i] = BridgeCalibrationPulse(i / capture->rate);
    for (unsigned i = 0; i < BridgeCalibrationPairs * 2; ++i)
        capture->calibrationStarts[i] = (unsigned)round(BridgeCalibrationPulseStart(i / 2, i % 2) * capture->rate);
    atomic_init(&capture->calibrationRequest, 0);
    return true;
}

static float nextCalibrationSample(BridgeCapture *c) {
    if (c->nextPulse >= BridgeCalibrationPairs * 2) return 0;
    unsigned frame = c->calibrationFrame++;
    unsigned start = c->calibrationStarts[c->nextPulse];
    if (frame < start) return 0;
    unsigned index = frame - start;
    float value = c->calibrationSamples[index];
    if (index + 1 == c->calibrationLength) ++c->nextPulse;
    return value;
}

static OSStatus captureIO(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                          const AudioTimeStamp *inputTime, AudioBufferList *output,
                          const AudioTimeStamp *outputTime, void *ref) {
    (void)device; (void)now; (void)inputTime; (void)outputTime;
    BridgeCapture *c = ref;
    if (output) {
        for (UInt32 i = 0; i < output->mNumberBuffers; ++i)
            if (output->mBuffers[i].mData)
                memset(output->mBuffers[i].mData, 0, output->mBuffers[i].mDataByteSize);
    }
    if (!input || input->mNumberBuffers == 0) return noErr;
    unsigned stride = input->mBuffers[0].mNumberChannels;
    const float *left = input->mBuffers[0].mData;
    if (!left || stride < 1 || stride > 2) return noErr;
    const float *right = stride == 2 ? left + 1 : left;
    unsigned rightStride = stride;
    unsigned count = input->mBuffers[0].mDataByteSize / sizeof(float) / stride;
    if (stride == 1 && c->channels == 2) {
        if (input->mNumberBuffers < 2 || input->mBuffers[1].mNumberChannels != 1 ||
            !input->mBuffers[1].mData) return noErr;
        right = input->mBuffers[1].mData;
        rightStride = 1;
        unsigned available = input->mBuffers[1].mDataByteSize / sizeof(float);
        if (available < count) count = available;
    }
    if (!count || count > ringSize) return noErr;

    WriteBatch a = beginWrite(c->primary, count);
    WriteBatch b = beginWrite(c->external, count);
    bool test = atomic_load_explicit(&c->tone, memory_order_relaxed);
    uint32_t calibration = atomic_load_explicit(&c->calibrationRequest, memory_order_relaxed);
    if (calibration && calibration != c->currentCalibration) {
        c->calibrationFrame = 0;
        c->nextPulse = 0;
    }
    c->currentCalibration = calibration;
    if (test && !c->toneWasEnabled) c->toneFrame = 0;
    c->toneWasEnabled = test;
    bool signal = false;
    for (unsigned i = 0; i < count; ++i) {
        float l = left[i * stride], r = right[i * rightStride];
        Frame x = {.left = isfinite(l) ? l : 0, .right = isfinite(r) ? r : 0};
        signal |= fabsf(x.left) > .00001f || fabsf(x.right) > .00001f;
        c->toneMix += c->toneSlew * ((float)test - c->toneMix);
        if (test || c->toneMix > .0001f) {
            float tone = c->toneFrame < c->toneLength ? c->toneSamples[c->toneFrame] : 0;
            if (++c->toneFrame == c->tonePeriod) c->toneFrame = 0;
            x.left += (tone - x.left) * c->toneMix;
            x.right += (tone - x.right) * c->toneMix;
        }
        c->calibrationMix += c->calibrationSlew * ((float)(calibration != 0) - c->calibrationMix);
        bool externalPulse = c->nextPulse % 2 != 0;
        float calibrationSample = calibration ? nextCalibrationSample(c) : 0;
        float background = 1 - c->calibrationMix;
        float mainPulse = externalPulse ? 0 : calibrationSample;
        float extraPulse = externalPulse ? calibrationSample : 0;
        if (a.space) a.output->frames[(a.write + i) & ringMask] =
            (Frame){x.left * background, x.right * background, mainPulse};
        if (b.space) b.output->frames[(b.write + i) & ringMask] =
            (Frame){x.left * background, x.right * background, extraPulse};
    }
    endWrite(a, count);
    endWrite(b, count);
    if (signal) atomic_store_explicit(&c->signal, true, memory_order_relaxed);
    atomic_fetch_add_explicit(&c->callbacks, 1, memory_order_relaxed);
    return noErr;
}

BridgeCapture *BridgeCaptureCreate(AudioDeviceID aggregate, uint32_t channels,
                                  BridgeOutput *a, BridgeOutput *b, OSStatus *error) {
    BridgeCapture *c = calloc(1, sizeof(*c));
    if (!c) {
        *error = -108;
        return NULL;
    }
    c->aggregate = aggregate;
    c->channels = channels;
    c->primary = a;
    c->external = b;
    AudioObjectPropertyAddress address = {
        kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
    };
    UInt32 size = sizeof(c->rate);
    *error = AudioObjectGetPropertyData(aggregate, &address, 0, NULL, &size, &c->rate);
    if (*error || !isfinite(c->rate) || c->rate < 8000 || c->rate > 384000) {
        if (!*error) *error = kAudioUnitErr_FormatNotSupported;
        free(c);
        return NULL;
    }
    if (!prepareTestTone(c) || !prepareCalibration(c)) {
        *error = -108;
        BridgeCaptureRelease(c);
        return NULL;
    }
    *error = AudioDeviceCreateIOProcID(aggregate, captureIO, c, &c->proc);
    if (*error) {
        BridgeCaptureRelease(c);
        return NULL;
    }
    return c;
}

OSStatus BridgeCaptureStart(BridgeCapture *c) {
    OSStatus status = AudioDeviceStart(c->aggregate, c->proc);
    c->started = status == noErr;
    return status;
}

bool BridgeCaptureDetach(BridgeCapture *c) {
    if (!c->proc) return true;
    if (c->started && AudioDeviceStop(c->aggregate, c->proc) == noErr) c->started = false;
    if (AudioDeviceDestroyIOProcID(c->aggregate, c->proc) != noErr) return false;
    c->proc = NULL;
    c->started = false;
    return true;
}

void BridgeCaptureRelease(BridgeCapture *c) {
    if (!c) return;
    free(c->toneSamples);
    free(c->calibrationSamples);
    free(c);
}
uint64_t BridgeCaptureCallbacks(BridgeCapture *c) { return atomic_load(&c->callbacks); }
bool BridgeCaptureHasSignal(BridgeCapture *c) { return atomic_load(&c->signal); }
void BridgeCaptureTestSound(BridgeCapture *c, bool enabled) { atomic_store(&c->tone, enabled); }

void BridgeCaptureCalibrate(BridgeCapture *c, bool enabled) {
    if (enabled && ++c->calibrationID == 0) ++c->calibrationID;
    atomic_store_explicit(&c->primary->calibrationEnabled, enabled, memory_order_release);
    atomic_store_explicit(&c->external->calibrationEnabled, enabled, memory_order_release);
    atomic_store(&c->calibrationRequest, enabled ? c->calibrationID : 0);
}
