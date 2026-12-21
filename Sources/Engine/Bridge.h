#pragma once
#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>

typedef struct BridgeOutput BridgeOutput;
typedef struct BridgeCapture BridgeCapture;
typedef struct BridgeMicrophone BridgeMicrophone;

enum { BridgeMinimumCutoffHz = 40, BridgeMaximumCutoffHz = 1000 };

typedef struct {
    float gain, cutoff, delayMS, boostDB;
    bool bass, mono, subsonic;
} BridgeSettings;

typedef struct {
    uint64_t callbacks, underruns, overruns;
    uint32_t queuedFrames;
    int32_t driftPPM;
    float peak;
} BridgeStats;

BridgeOutput *BridgeOutputCreate(AudioDeviceID device, double captureRate, OSStatus *error);
OSStatus BridgeOutputStart(BridgeOutput *output);
void BridgeOutputSilence(BridgeOutput *output);
bool BridgeOutputClose(BridgeOutput *output);
void BridgeOutputDestroy(BridgeOutput *output);
void BridgeOutputConfigure(BridgeOutput *output, BridgeSettings settings);
void BridgeOutputSetCalibrationGain(BridgeOutput *output, float systemGain);
BridgeStats BridgeOutputStats(BridgeOutput *output);
BridgeCapture *BridgeCaptureCreate(AudioDeviceID aggregate, uint32_t channels,
                                  BridgeOutput *primary, BridgeOutput *external, OSStatus *error);
OSStatus BridgeCaptureStart(BridgeCapture *capture);
bool BridgeCaptureDetach(BridgeCapture *capture);
uint64_t BridgeCaptureCallbacks(BridgeCapture *capture);
bool BridgeCaptureHasSignal(BridgeCapture *capture);
void BridgeCaptureTestSound(BridgeCapture *capture, bool enabled);
void BridgeCaptureCalibrate(BridgeCapture *capture, bool enabled);
void BridgeCaptureRelease(BridgeCapture *capture);

BridgeMicrophone *BridgeMicrophoneStart(AudioDeviceID device, OSStatus *error);
double BridgeMicrophoneRate(BridgeMicrophone *microphone);
uint32_t BridgeMicrophoneFrames(BridgeMicrophone *microphone);
OSStatus BridgeMicrophoneError(BridgeMicrophone *microphone);
OSStatus BridgeMicrophoneStop(BridgeMicrophone *microphone);
const float *BridgeMicrophoneSamples(BridgeMicrophone *microphone);
void BridgeMicrophoneDestroy(BridgeMicrophone *microphone);

enum { BridgeCalibrationPairs = 3, BridgeMaxDelayMS = 1000 };
#define BridgeCalibrationPeak .18f
typedef enum {
    BridgeCalibrationMeasured = 0,
    BridgeCalibrationNoSignal,
    BridgeCalibrationUnstable,
    BridgeCalibrationOutOfRange
} BridgeCalibrationStatus;
typedef struct {
    BridgeCalibrationStatus status;
    double offsetMS, spreadMS;
} BridgeCalibrationResult;

double BridgeCalibrationPulseStart(unsigned pair, bool external);
double BridgeCalibrationPulseLength(void);
float BridgeCalibrationPulse(double time);
double BridgeCalibrationListenTime(void);
BridgeCalibrationResult BridgeCalibrationEstimate(const float *samples, uint32_t frames, double rate);
