// Access the actual capture and render callbacks with synthetic HAL buffers.
#include "../Sources/Engine/Bridge.c"
#include <assert.h>
#include <stdio.h>

static void near(float actual, float expected, float tolerance) {
    assert(fabsf(actual - expected) < tolerance);
}

static double rms(double rate, double hz, BridgeSettings settings) {
    BridgeDSP *dsp = BridgeDSPCreate(rate);
    assert(dsp);
    BridgeDSPConfigure(dsp, settings);
    double sum = 0;
    for (unsigned i = 0; i < (unsigned)rate; ++i) {
        float l = .5f * (float)sin(2 * M_PI * hz * i / rate);
        float r = l;
        BridgeDSPProcess(dsp, &l, &r);
        if (i >= rate / 2) sum += l * l;
    }
    BridgeDSPDestroy(dsp);
    return sqrt(sum / (rate / 2));
}

static void checkDelay(double rate, float delayMS) {
    BridgeDSP *dsp = BridgeDSPCreate(rate);
    assert(dsp);
    BridgeDSPConfigure(dsp, (BridgeSettings){.gain = 1, .cutoff = 100, .delayMS = delayMS});
    for (unsigned i = 0; i < (unsigned)rate; ++i) {
        float l = 0, r = 0;
        BridgeDSPProcess(dsp, &l, &r);
    }
    unsigned actual = (unsigned)round(rate * delayMS / 1000);
    for (unsigned i = 0; i <= actual + 1; ++i) {
        float l = i == 0 ? .8f : 0, r = i == 0 ? -.3f : 0;
        BridgeDSPProcess(dsp, &l, &r);
        near(l, i == actual ? .8f : 0, .0001f);
        near(r, i == actual ? -.3f : 0, .0001f);
    }
    BridgeDSPDestroy(dsp);
}

static void testDSP(double rate) {
    BridgeSettings settings = {.gain = 1, .cutoff = 100, .bass = true};
    double bass = rms(rate, 40, settings), cutoff = rms(rate, 100, settings), treble = rms(rate, 1000, settings);
    double suppression = 20 * log10(bass / treble);
    assert(suppression >= 35);
    near((float)(cutoff / bass), .5128f, .004f);
    printf("%.0f Hz: 1 kHz attenuation relative to 40 Hz = %.2f dB\n", rate, suppression);
    BridgeSettings wider = {.gain = 1, .cutoff = 250, .bass = true};
    double narrowRMS = rms(rate, 650, wider);
    wider.cutoff = BridgeMaximumCutoffHz;
    assert(rms(rate, 650, wider) > narrowRMS * 25);
    near((float)rms(rate, 1000, wider), .17678f, .002f);

    settings.subsonic = true;
    double protected = rms(rate, 20, settings);
    settings.subsonic = false;
    assert(protected < .4 * rms(rate, 20, settings));
    settings.bass = false;
    near((float)rms(rate, 1000, settings), .35355f, .002f);
    BridgeSettings boosted = {.gain = .4f, .cutoff = 180, .bass = true};
    double unboostedRMS = rms(rate, 80, boosted);
    boosted.boostDB = 6;
    near((float)(rms(rate, 80, boosted) / unboostedRMS), 1.9953f, .01f);
    boosted.gain = 1;
    BridgeDSP *limited = BridgeDSPCreate(rate);
    assert(limited);
    BridgeDSPConfigure(limited, boosted);
    bool reachedLimit = false;
    for (unsigned i = 0; i < (unsigned)rate; ++i) {
        float l = .99f * (float)sin(2 * M_PI * 70 * i / rate);
        float r = .5f * l;
        BridgeDSPProcess(limited, &l, &r);
        assert(fabsf(l) <= .95001f);
        near(r, l * .5f, .0001f);
        reachedLimit |= fabsf(l) > .94f;
    }
    assert(reachedLimit);
    BridgeDSPDestroy(limited);

    checkDelay(rate, 173);
    checkDelay(rate, BridgeMaxDelayMS);

    BridgeDSP *dsp = BridgeDSPCreate(rate);
    assert(dsp);
    settings.delayMS = 0;
    settings.mono = true;
    for (unsigned i = 0; i < (unsigned)rate; ++i) {
        float l = .9f, r = -.3f;
        BridgeDSPConfigure(dsp, settings);
        BridgeDSPProcess(dsp, &l, &r);
        if (i == (unsigned)rate - 1) {
            near(l, .3f, .0002f);
            near(r, .3f, .0002f);
        }
    }
    settings.gain = 0;
    BridgeDSPConfigure(dsp, settings);
    for (unsigned i = 0; i < (unsigned)rate; ++i) {
        float l = 1, r = 1;
        BridgeDSPProcess(dsp, &l, &r);
        if (i == (unsigned)rate - 1) near(l, 0, .0001f);
    }
    settings.gain = 1;
    settings.mono = false;
    BridgeDSPConfigure(dsp, settings);
    float l = 0, r = 0;
    for (unsigned i = 0; i < (unsigned)rate; ++i) {
        l = 2;
        r = -2;
        BridgeDSPProcess(dsp, &l, &r);
        assert(l <= 1 && r >= -1);
    }
    near(l, 1, .0001f);
    near(r, -1, .0001f);
    BridgeDSPDestroy(dsp);
}

static BridgeOutput *mockOutput(double rate, unsigned channels, bool bass) {
    BridgeOutput *o = calloc(1, sizeof(*o));
    assert(o);
    o->channels = channels;
    o->renderRate = rate;
    o->ratio = 48000 / rate;
    o->target = 1704;
    o->dsp = BridgeDSPCreate(rate);
    assert(o->dsp);
    BridgeOutputConfigure(o, (BridgeSettings){.gain = 1, .cutoff = 100, .bass = bass});
    prepareKernel(o);
    return o;
}

static double renderEnergy(BridgeOutput *o, unsigned count) {
    float samples[512] = {0};
    AudioBufferList buffers = {1, {{o->channels, count * o->channels * sizeof(float), samples}}};
    assert(render(o, NULL, NULL, 0, count, &buffers) == noErr);
    double energy = 0;
    for (unsigned i = 0; i < count * o->channels; ++i) {
        assert(isfinite(samples[i]) && fabsf(samples[i]) <= 1);
        energy += (double)samples[i] * samples[i];
    }
    return energy;
}

static void testShutdownWithQueuedAudio(void) {
    BridgeOutput *output = mockOutput(48000, 2, false);
    BridgeOutputConfigure(output, (BridgeSettings){.gain = 1, .cutoff = 100, .delayMS = 190});
    for (unsigned block = 0; block < 90; ++block) {
        WriteBatch batch = beginWrite(output, 256);
        assert(batch.space);
        for (unsigned i = 0; i < 256; ++i)
            output->frames[(batch.write + i) & ringMask] = (Frame){.left = .4f, .right = -.3f};
        endWrite(batch, 256);
        renderEnergy(output, 256);
    }
    assert(BridgeOutputStats(output).peak > .3f);
    uint64_t read = atomic_load(&output->read);
    assert(atomic_load(&output->write) > read);

    BridgeOutputSilence(output);
    float samples[512];
    for (unsigned i = 0; i < 512; ++i) samples[i] = 1;
    AudioBufferList buffers = {1, {{2, sizeof(samples), samples}}};
    AudioUnitRenderActionFlags flags = 0;
    assert(render(output, &flags, NULL, 0, 256, &buffers) == noErr);
    assert(flags & kAudioUnitRenderAction_OutputIsSilence);
    for (unsigned i = 0; i < 512; ++i) assert(samples[i] == 0);
    assert(atomic_load(&output->read) == read);
    assert(BridgeOutputStats(output).peak == 0);
    assert(BridgeOutputClose(output) && BridgeOutputClose(output));
    BridgeOutputDestroy(output);
    puts("Shutdown discards queued and delayed audio without rendering it.");
}

static void testWideCutoffSnapshot(void) {
    BridgeOutput *output = mockOutput(44100, 2, true);
    BridgeOutputConfigure(output, (BridgeSettings){
        .gain = .75f, .cutoff = 1000, .delayMS = BridgeMaxDelayMS, .boostDB = 6,
        .bass = true, .mono = true, .subsonic = true
    });
    BridgeSettings stored = settings(output);
    assert(stored.gain == .75f && stored.cutoff == 1000 && stored.delayMS == BridgeMaxDelayMS);
    assert(stored.boostDB == 6 && stored.bass && stored.mono && stored.subsonic);
    BridgeOutputDestroy(output);
}

static void testBassModeSwitch(void) {
    BridgeOutput *mac = mockOutput(44100, 2, false);
    BridgeOutput *speaker = mockOutput(44100, 2, false);
    BridgeCapture capture = {.primary = mac, .external = speaker, .channels = 2, .rate = 44100};
    assert(prepareTestTone(&capture));
    mac->ratio = 1;
    speaker->ratio = 1;
    prepareKernel(mac);
    prepareKernel(speaker);
    float input[512] = {0};
    AudioBufferList buffers = {1, {{2, sizeof(input), input}}};
    double pipEnergy = 0;
    for (unsigned mode = 0; mode < 3; ++mode) {
        BridgeOutputConfigure(speaker, (BridgeSettings){
            .gain = .4896f, .cutoff = mode == 0 ? 100 : 180, .bass = true
        });
        BridgeCaptureTestSound(&capture, mode == 2);
        double energy = 0;
        for (unsigned block = 0; block < 360; ++block) {
            for (unsigned i = 0; i < 256; ++i) {
                double time = (block * 256 + i) / 44100.0;
                float bass = .2f * (float)sin(2 * M_PI * 150 * time);
                input[2 * i] = input[2 * i + 1] = mode == 2 ? 0 : bass;
            }
            assert(captureIO(0, NULL, &buffers, NULL, NULL, NULL, &capture) == noErr);
            renderEnergy(mac, 256);
            double rendered = renderEnergy(speaker, 256);
            if (block >= 100) energy += rendered;
        }
        if (mode == 0) pipEnergy = energy;
        if (mode == 1) {
            double lift = 10 * log10(energy / pipEnergy);
            assert(lift > 10 && BridgeOutputStats(speaker).peak > .05f);
            printf("Bass mode: 150 Hz at 180 Hz cutoff is %.1f dB louder than at 100 Hz\n", lift);
        }
        if (mode == 2) {
            assert(energy > .5 && BridgeOutputStats(speaker).peak > .01f);
            printf("Bass calibration reaches the external output through the low-pass chain\n");
        }
    }
    BridgeOutputDestroy(mac);
    BridgeOutputDestroy(speaker);
    free(capture.toneSamples);
}

static double strikeComponent(const BridgeCapture *capture, double frequency) {
    unsigned frames = (unsigned)(capture->rate * .05);
    double real = 0, imaginary = 0;
    for (unsigned i = 0; i < frames; ++i) {
        double phase = 2 * M_PI * frequency * i / capture->rate;
        real += capture->toneSamples[i] * cos(phase);
        imaginary += capture->toneSamples[i] * sin(phase);
    }
    return 2 * hypot(real, imaginary) / frames;
}

static void testCalibrationStrike(double rate) {
    BridgeCapture capture = {.rate = rate};
    assert(prepareTestTone(&capture));
    assert(capture.tonePeriod > capture.toneLength);
    assert(capture.toneSamples[0] == 0);
    assert(fabsf(capture.toneSamples[capture.toneLength - 1]) < .00001f);
    float peak = 0;
    for (unsigned i = 0; i < capture.toneLength; ++i)
        peak = fmaxf(peak, fabsf(capture.toneSamples[i]));
    assert(peak > .1f && peak <= .19001f);
    assert(strikeComponent(&capture, 108) > .035);
    assert(strikeComponent(&capture, 1840) > .020);
    printf("Calibration strike at %.0f Hz: bass and chime present, peak %.3f of full scale\n", rate, peak);
    free(capture.toneSamples);
}

static void testRouting(void) {
    BridgeOutput *a = mockOutput(48000, 2, false);
    BridgeOutput *b = mockOutput(44100, 1, true);
    BridgeCapture capture = {.primary = a, .external = b, .channels = 2, .rate = 48000};
    float input[512];
    AudioBufferList buffers = {1, {{2, sizeof(input), input}}};
    unsigned captureFrames = 0, primaryFrames = 0, externalFrames = 0;
    double primaryEnergy = 0, externalEnergy = 0;
    while (captureFrames < 48000 * 90) {
        double captureTime = captureFrames / 48000.0;
        double primaryTime = primaryFrames / 48004.8;
        double externalTime = externalFrames / 44091.18;
        if (captureTime <= primaryTime && captureTime <= externalTime) {
            for (unsigned i = 0; i < 256; ++i) {
                float v = .25f * (float)sin(2 * M_PI * 1000 * (captureFrames + i) / 48000);
                input[2 * i] = v;
                input[2 * i + 1] = v;
            }
            assert(captureIO(0, NULL, &buffers, NULL, NULL, NULL, &capture) == noErr);
            captureFrames += 256;
        } else if (primaryTime <= externalTime) {
            primaryEnergy += renderEnergy(a, 128);
            primaryFrames += 128;
        } else {
            externalEnergy += renderEnergy(b, 191);
            externalFrames += 191;
        }
    }
    assert(BridgeCaptureHasSignal(&capture));
    assert(BridgeCaptureCallbacks(&capture) > 16000);
    assert(primaryEnergy / primaryFrames > .05);
    assert(externalEnergy / externalFrames < .000001);
    for (unsigned route = 0; route < 2; ++route) {
        BridgeStats s = BridgeOutputStats(route == 0 ? a : b);
        assert(s.underruns == 0 && s.overruns == 0);
        assert(s.queuedFrames > 900 && s.queuedFrames < 2600);
        printf("Route %u: 90 simulated seconds, %u queued frames, %d ppm, zero xruns\n",
               route + 1, s.queuedFrames, s.driftPPM);
    }
    for (unsigned i = 0; i < 80; ++i) renderEnergy(a, 128);
    assert(BridgeOutputStats(a).underruns == 1);
    for (unsigned i = 0; i < 12; ++i)
        assert(captureIO(0, NULL, &buffers, NULL, NULL, NULL, &capture) == noErr);
    assert(renderEnergy(a, 128) > 0);
    BridgeOutputDestroy(a);
    BridgeOutputDestroy(b);
}

static BridgeCalibrationResult simulatedCalibration(double rate, double offset, bool jitter, bool missing) {
    uint32_t frames = (uint32_t)ceil(rate * (BridgeCalibrationListenTime() + .15));
    float *recording = calloc(frames, sizeof(float));
    assert(recording);
    uint32_t random = 17;
    for (uint32_t i = 0; i < frames; ++i) {
        random = 1664525u * random + 1013904223u;
        recording[i] = ((float)(random >> 16) / 65535 - .5f) * .007f;
    }
    double primaryLag = .145 - fmin(0, offset);
    for (unsigned pair = 0; pair < BridgeCalibrationPairs; ++pair) {
        for (unsigned route = 0; route < 2; ++route) {
            if (route && missing) continue;
            double lag = primaryLag + (route ? offset : 0);
            if (route && jitter && pair == 1) lag += .065;
            double arrival = BridgeCalibrationPulseStart(pair, route != 0) + lag;
            uint32_t start = (uint32_t)round(rate * arrival);
            uint32_t length = (uint32_t)ceil(rate * BridgeCalibrationPulseLength());
            uint32_t echo = (uint32_t)round(rate * .022);
            assert(start + length + echo < frames);
            for (uint32_t i = 0; i < length; ++i) {
                float pulse = BridgeCalibrationPulse(i / rate) * (route ? -.32f : .45f);
                recording[start + i] += pulse;
                recording[start + i + echo] += .28f * pulse;
            }
        }
    }
    BridgeCalibrationResult result = BridgeCalibrationEstimate(recording, frames, rate);
    free(recording);
    return result;
}

static void testAcousticCalibration(void) {
    BridgeCalibrationResult bluetooth = simulatedCalibration(48000, .196, false, false);
    assert(bluetooth.status == BridgeCalibrationMeasured);
    assert(fabs(bluetooth.offsetMS - 196) < 1);
    assert(bluetooth.spreadMS < 1);
    BridgeCalibrationResult negative = simulatedCalibration(44100, -.084, false, false);
    assert(negative.status == BridgeCalibrationMeasured && fabs(negative.offsetMS + 84) < 1);
    BridgeCalibrationResult longDelay = simulatedCalibration(48000, 1, false, false);
    assert(longDelay.status == BridgeCalibrationMeasured && fabs(longDelay.offsetMS - 1000) < 1);
    BridgeCalibrationResult longNegative = simulatedCalibration(44100, -.94, false, false);
    assert(longNegative.status == BridgeCalibrationMeasured && fabs(longNegative.offsetMS + 940) < 1);
    assert(simulatedCalibration(48000, .18, false, true).status == BridgeCalibrationNoSignal);
    assert(simulatedCalibration(48000, .18, true, false).status == BridgeCalibrationUnstable);
    assert(simulatedCalibration(48000, 1.10, false, false).status == BridgeCalibrationOutOfRange);
    puts("Acoustic calibration measures both offset directions and rejects missing, unstable and out-of-range pulses.");
}

static void testCalibrationPlayback(void) {
    BridgeOutput *primary = mockOutput(48000, 2, false);
    BridgeOutput *external = mockOutput(48000, 2, false);
    BridgeCapture capture = {.primary = primary, .external = external, .channels = 2, .rate = 48000};
    assert(prepareTestTone(&capture) && prepareCalibration(&capture));
    BridgeSettings muted = {.gain = 0, .cutoff = 40, .delayMS = BridgeMaxDelayMS, .bass = true};
    BridgeOutputConfigure(primary, muted);
    BridgeOutputConfigure(external, muted);
    BridgeOutputSetCalibrationGain(primary, 1);
    BridgeOutputSetCalibrationGain(external, .5f);
    BridgeCaptureCalibrate(&capture, true);
    float input[512] = {0};
    AudioBufferList buffers = {1, {{2, sizeof(input), input}}};
    double energy[BridgeCalibrationPairs * 2][2] = {{0}};
    unsigned end = capture.calibrationStarts[BridgeCalibrationPairs * 2 - 1] + capture.calibrationLength + 4096;
    double outputEnergy[2] = {0};
    for (unsigned first = 0; first < end; first += 256) {
        assert(captureIO(0, NULL, &buffers, NULL, NULL, NULL, &capture) == noErr);
        for (unsigned frame = first; frame < first + 256; ++frame) {
            unsigned index = frame & ringMask;
            for (unsigned pulse = 0; pulse < BridgeCalibrationPairs * 2; ++pulse) {
                if (frame < capture.calibrationStarts[pulse] ||
                    frame >= capture.calibrationStarts[pulse] + capture.calibrationLength) continue;
                float a = primary->frames[index].calibration;
                float b = external->frames[index].calibration;
                energy[pulse][0] += a * a;
                energy[pulse][1] += b * b;
            }
        }
        outputEnergy[0] += renderEnergy(primary, 256);
        outputEnergy[1] += renderEnergy(external, 256);
        assert(BridgeOutputStats(primary).peak <= BridgeCalibrationPeak);
        assert(BridgeOutputStats(external).peak <= BridgeCalibrationPeak);
    }
    for (unsigned i = 0; i < BridgeCalibrationPairs * 2; ++i) {
        assert(energy[i][i % 2] > 1);
        assert(energy[i][1 - i % 2] == 0);
    }
    assert(outputEnergy[0] > 1 && outputEnergy[1] > 1);
    assert(fabs(outputEnergy[1] / outputEnergy[0] - .25) < .02);
    assert(settings(primary).gain == 0 && settings(external).gain == 0);
    BridgeCaptureCalibrate(&capture, false);
    for (unsigned i = 0; i < 512; ++i) input[i] = .2f;
    for (unsigned i = 0; i < 40; ++i)
        assert(captureIO(0, NULL, &buffers, NULL, NULL, NULL, &capture) == noErr);
    uint64_t last = (atomic_load(&primary->write) - 1) & ringMask;
    near(primary->frames[last].left, .2f, .001f);
    near(external->frames[last].left, .2f, .001f);
    assert(renderEnergy(primary, 256) == 0 && renderEnergy(external, 256) == 0);
    BridgeOutputDestroy(primary);
    BridgeOutputDestroy(external);
    free(capture.toneSamples);
    free(capture.calibrationSamples);
    puts("Capped calibration pulses bypass the profile mute; normal PCM keeps its original gain.");
}

int main(void) {
    testDSP(44100);
    testDSP(48000);
    testDSP(96000);
    testRouting();
    testBassModeSwitch();
    testCalibrationStrike(44100);
    testCalibrationStrike(48000);
    testWideCutoffSnapshot();
    testShutdownWithQueuedAudio();
    testAcousticCalibration();
    testCalibrationPlayback();
    puts("DSP and routing checks passed.");
    return 0;
}
