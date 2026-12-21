#include "Bridge.h"
#include <AudioToolbox/AudioToolbox.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>

// All pulses share the same source clock and traverse the normal playback rings.
// Allow previously buffered program audio to clear before the first measurement.
static const double firstPulse = .42 + BridgeMaxDelayMS / 1000.0;
static const double spacing = 1.55;
static const double pairLength = 3.15;
static const double pulseLength = .082;
static const double maxArrivalLag = 1.35;
static const double recordingMargin = 1.3;

double BridgeCalibrationPulseStart(unsigned pair, bool external) {
    return firstPulse + pair * pairLength + (external ? spacing : 0);
}

double BridgeCalibrationPulseLength(void) { return pulseLength; }

double BridgeCalibrationListenTime(void) {
    return BridgeCalibrationPulseStart(BridgeCalibrationPairs - 1, true) + pulseLength + maxArrivalLag + .08;
}

float BridgeCalibrationPulse(double time) {
    if (time < 0 || time >= pulseLength) return 0;
    double phase = 2 * M_PI * (420 * time + .5 * (2750 - 420) * time * time / pulseLength);
    double edge = fmin(1.0, fmin(time, pulseLength - time) / .008);
    return (float)(BridgeCalibrationPeak * edge * edge * (3 - 2 * edge) * sin(phase));
}

struct BridgeMicrophone {
    AudioUnit unit;
    Float64 rate;
    UInt32 channels, slice;
    float *scratch, *recorded;
    uint32_t capacity;
    bool started, initialized;
    _Atomic uint32_t frames;
    _Atomic OSStatus error;
};

static OSStatus recordInput(void *user, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                            UInt32 bus, UInt32 count, AudioBufferList *unused) {
    (void)bus; (void)unused;
    BridgeMicrophone *mic = user;
    if (count > mic->slice) {
        atomic_store_explicit(&mic->error, kAudioUnitErr_TooManyFramesToProcess, memory_order_relaxed);
        return noErr;
    }
    uint32_t written = atomic_load_explicit(&mic->frames, memory_order_relaxed);
    if (written >= mic->capacity) return noErr;
    AudioBufferList input = {1, {{mic->channels, count * mic->channels * sizeof(float), mic->scratch}}};
    OSStatus status = AudioUnitRender(mic->unit, flags, time, 1, count, &input);
    if (status != noErr) {
        atomic_store_explicit(&mic->error, status, memory_order_relaxed);
        return noErr;
    }
    uint32_t available = input.mBuffers[0].mDataByteSize / sizeof(float) / mic->channels;
    // Missing samples would invalidate the time axis for correlation.
    if (available < count || !input.mBuffers[0].mData) {
        atomic_store_explicit(&mic->error, kAudioUnitErr_InvalidPropertyValue, memory_order_relaxed);
        return noErr;
    }
    const float *data = input.mBuffers[0].mData;
    count = count < mic->capacity - written ? count : mic->capacity - written;
    for (UInt32 frame = 0; frame < count; ++frame) {
        float sample = data[frame * mic->channels];
        mic->recorded[written + frame] = isfinite(sample) ? sample : 0;
    }
    atomic_store_explicit(&mic->frames, written + count, memory_order_release);
    return noErr;
}

BridgeMicrophone *BridgeMicrophoneStart(AudioDeviceID device, OSStatus *error) {
    BridgeMicrophone *mic = calloc(1, sizeof(*mic));
    if (!mic) {
        *error = -108;
        return NULL;
    }
    atomic_init(&mic->frames, 0);
    atomic_init(&mic->error, noErr);
    AudioComponentDescription kind = {
        .componentType = kAudioUnitType_Output, .componentSubType = kAudioUnitSubType_HALOutput,
        .componentManufacturer = kAudioUnitManufacturer_Apple
    };
    AudioComponent component = AudioComponentFindNext(NULL, &kind);
    *error = component ? AudioComponentInstanceNew(component, &mic->unit) : kAudio_ParamError;
    if (*error) goto failure;
    UInt32 enabled = 1, disabled = 0;
    *error = AudioUnitSetProperty(mic->unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input,
                                  1, &enabled, sizeof(enabled));
    if (*error) goto failure;
    *error = AudioUnitSetProperty(mic->unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output,
                                  0, &disabled, sizeof(disabled));
    if (*error) goto failure;
    *error = AudioUnitSetProperty(mic->unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                  0, &device, sizeof(device));
    if (*error) goto failure;
    AudioStreamBasicDescription hardware = {0};
    UInt32 size = sizeof(hardware);
    *error = AudioUnitGetProperty(mic->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input,
                                  1, &hardware, &size);
    if (*error) goto failure;
    mic->rate = hardware.mSampleRate;
    mic->channels = hardware.mChannelsPerFrame;
    if (!isfinite(mic->rate) || mic->rate < 8000 || mic->rate > 384000 ||
        !mic->channels || mic->channels > 8) {
        *error = kAudioUnitErr_FormatNotSupported;
        goto failure;
    }
    AudioStreamBasicDescription pcm = {
        .mSampleRate = mic->rate, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagsNativeFloatPacked,
        .mBytesPerPacket = mic->channels * sizeof(float), .mFramesPerPacket = 1,
        .mBytesPerFrame = mic->channels * sizeof(float), .mChannelsPerFrame = mic->channels, .mBitsPerChannel = 32
    };
    *error = AudioUnitSetProperty(mic->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output,
                                  1, &pcm, sizeof(pcm));
    if (*error) goto failure;
    mic->slice = 8192;
    *error = AudioUnitSetProperty(mic->unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global,
                                  0, &mic->slice, sizeof(mic->slice));
    if (*error) goto failure;
    mic->capacity = (uint32_t)ceil((BridgeCalibrationListenTime() + recordingMargin) * mic->rate);
    mic->scratch = calloc((size_t)mic->slice * mic->channels, sizeof(float));
    mic->recorded = calloc(mic->capacity, sizeof(float));
    if (!mic->scratch || !mic->recorded) {
        *error = -108;
        goto failure;
    }
    AURenderCallbackStruct callback = {recordInput, mic};
    *error = AudioUnitSetProperty(mic->unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global,
                                  0, &callback, sizeof(callback));
    if (*error) goto failure;
    *error = AudioUnitInitialize(mic->unit);
    if (*error) goto failure;
    mic->initialized = true;
    *error = AudioOutputUnitStart(mic->unit);
    if (*error) goto failure;
    mic->started = true;
    return mic;

failure:
    BridgeMicrophoneDestroy(mic);
    return NULL;
}

double BridgeMicrophoneRate(BridgeMicrophone *mic) { return mic->rate; }
uint32_t BridgeMicrophoneFrames(BridgeMicrophone *mic) { return atomic_load_explicit(&mic->frames, memory_order_acquire); }
OSStatus BridgeMicrophoneError(BridgeMicrophone *mic) { return atomic_load(&mic->error); }
const float *BridgeMicrophoneSamples(BridgeMicrophone *mic) { return mic->started ? NULL : mic->recorded; }

OSStatus BridgeMicrophoneStop(BridgeMicrophone *mic) {
    if (!mic->started) return noErr;
    OSStatus status = AudioOutputUnitStop(mic->unit);
    if (status == noErr) mic->started = false;
    return status;
}

void BridgeMicrophoneDestroy(BridgeMicrophone *mic) {
    if (!mic) return;
    BridgeMicrophoneStop(mic);
    if (mic->initialized) AudioUnitUninitialize(mic->unit);
    if (mic->unit && AudioComponentInstanceDispose(mic->unit) != noErr) return;
    free(mic->scratch);
    free(mic->recorded);
    free(mic);
}

static bool findPulse(const float *mono, size_t count, const float *reference, size_t length,
                      double referenceEnergy, double rate, double nominal, double *arrival) {
    size_t first = (size_t)ceil((nominal - .06) * rate);
    size_t end = (size_t)ceil((nominal + maxArrivalLag) * rate);
    if (count < length || first >= count - length) return false;
    if (end > count - length) end = count - length;
    double best = 0;
    size_t position = first;
    for (size_t i = first; i <= end; ++i) {
        double product = 0, energy = 0;
        for (size_t j = 0; j < length; ++j) {
            double sample = mono[i + j];
            product += sample * reference[j];
            energy += sample * sample;
        }
        // Reject low-level matches and tolerate inverted polarity on a speaker.
        if (energy < .0004 * .0004 * length) continue;
        double score = fabs(product) / sqrt(energy * referenceEnergy);
        if (score > best) {
            best = score;
            position = i;
        }
    }
    if (best < .27) return false;
    *arrival = position / rate;
    return true;
}

BridgeCalibrationResult BridgeCalibrationEstimate(const float *samples, uint32_t frames, double sourceRate) {
    BridgeCalibrationResult result = {.status = BridgeCalibrationNoSignal};
    double listenTime = BridgeCalibrationListenTime();
    if (!samples || !isfinite(sourceRate) || sourceRate < 8000 || sourceRate > 384000 ||
        frames < floor(listenTime * sourceRate) ||
        frames > ceil((listenTime + recordingMargin) * sourceRate)) return result;
    unsigned decimation = (unsigned)sourceRate / 8000;
    double rate = sourceRate / decimation;
    size_t count = frames / decimation;
    size_t length = (size_t)ceil(pulseLength * rate);
    float *mono = malloc((count + length) * sizeof(float));
    if (!mono) return result;
    float *reference = mono + count;

    for (size_t i = 0; i < count; ++i) {
        double sum = 0;
        for (unsigned j = 0; j < decimation; ++j) {
            float sample = samples[i * decimation + j];
            if (isfinite(sample)) sum += sample;
        }
        mono[i] = (float)(sum / decimation);
    }
    double energy = 0;
    for (size_t i = 0; i < length; ++i) {
        double sum = 0;
        for (unsigned j = 0; j < decimation; ++j)
            sum += BridgeCalibrationPulse((double)(i * decimation + j) / sourceRate);
        reference[i] = (float)(sum / decimation);
        energy += (double)reference[i] * reference[i];
    }

    double offsets[BridgeCalibrationPairs];
    for (unsigned pair = 0; pair < BridgeCalibrationPairs; ++pair) {
        double primary, external;
        if (!findPulse(mono, count, reference, length, energy, rate,
                       BridgeCalibrationPulseStart(pair, false), &primary) ||
            !findPulse(mono, count, reference, length, energy, rate,
                       BridgeCalibrationPulseStart(pair, true), &external)) {
            free(mono);
            return result;
        }
        offsets[pair] = (external - primary - spacing) * 1000;
    }
    free(mono);
    double minimum = fmin(offsets[0], fmin(offsets[1], offsets[2]));
    double maximum = fmax(offsets[0], fmax(offsets[1], offsets[2]));
    result.offsetMS = offsets[0] + offsets[1] + offsets[2] - minimum - maximum;
    result.spreadMS = maximum - minimum;
    if (result.spreadMS > 25) result.status = BridgeCalibrationUnstable;
    else if (round(fabs(result.offsetMS)) > BridgeMaxDelayMS) result.status = BridgeCalibrationOutOfRange;
    else result.status = BridgeCalibrationMeasured;
    return result;
}
