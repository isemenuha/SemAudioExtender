# How SemAudioExtender routes audio

```mermaid
flowchart LR
    Apps[System audio] --> Tap[Stereo process tap]
    Tap --> Capture[Private capture device]
    Capture --> A[Primary ring buffer]
    Capture --> B[Secondary ring buffer]
    A --> C[Resample and delay]
    B --> D[Resample, optional bass filter and delay]
    C --> E[Primary output]
    D --> F[Secondary output]
```

## Starting and stopping playback

[HAL.swift](Sources/App/HAL.swift) enumerates physical devices and reads their identifiers, stream formats and volume properties. Each picker can select an eligible output, including an external device in the primary role.

[AudioSession.swift](Sources/App/AudioSession.swift) creates a stereo global Core Audio process tap that excludes the app itself to prevent feedback. A temporary private aggregate device reads the tap. The app leaves the system default output selection in place.

The session opens two HAL output audio units and waits for both render callbacks before starting capture. The tap uses `mutedWhenTapped` to suppress duplicate playback. On shutdown the session silences and closes the outputs, discards buffered frames, stops capture and releases the aggregate device and tap. Startup failures use the same cleanup path. If Core Audio cannot confirm callback removal, the session retains the associated buffers to avoid releasing memory still in use.

[SessionController.swift](Sources/App/SessionController.swift) tracks the user's switch separately from the active route. It monitors devices, formats and stream progress. Sleep, disconnection or a format change can interrupt the route. With the switch enabled, the controller can restore playback when the pair is available again.

## Two independent audio clocks

[Bridge.c](Sources/Engine/Bridge.c) writes stereo frames into a separate single-producer, single-consumer ring buffer for each output. Each buffer holds 65,536 frames. Atomic indices synchronize capture and render without taking a mutex in the audio callback.

Each output resamples to its own device rate. A 24-tap, 128-phase windowed sinc resampler adjusts its ratio according to buffer occupancy, with correction limited to ±0.4%. This compensates for clock drift during playback. A separate delay line handles the audible offset between speakers. Diagnostics show buffer occupancy, correction in ppm, underruns, overruns and recent PCM peaks.

## Levels and filtering

When Follow macOS Volume is enabled, the controller observes the default device through Core Audio. It avoids applying the same gain twice to that device and scales the other output digitally. System mute silences both paths.

[DSP.c](Sources/Engine/DSP.c) keeps the primary path full range. Bass Boost cascades two second-order Butterworth low-pass sections on the secondary path for a fourth-order Linkwitz–Riley response, about −6 dB at cutoff and a 24 dB/octave roll-off. Optional mono averages the channels. A switchable 35 Hz high-pass filter limits very low frequencies. A linked stereo limiter controls peaks after bass gain. Delay changes crossfade between read positions.

## Acoustic calibration

[Calibration.c](Sources/Engine/Calibration.c) captures the built-in microphone during Auto Sync. Three pairs of broadband pulses travel through the output queues and resamplers. The pulses bypass the listening profile's gain, mute, bass filter and offset. Music fades out before measurement and returns after completion or cancellation.

The estimator correlates microphone samples with a reference pulse, subtracts the scheduled separation between outputs and takes the median of three offsets. It rejects missing signals, a spread above 25 ms and offsets outside ±1,000 ms. Positive values delay the primary output. Negative values delay the secondary output.

## Local data

The microphone recording lives in memory for analysis. [Profiles.swift](Sources/App/Profiles.swift) stores settings in UserDefaults, keyed by the pair of device identifiers. A format fingerprint helps the app flag a profile for review when hardware settings change. The app uses system frameworks and requires no third-party package manager.
