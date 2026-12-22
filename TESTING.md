# Reviewing SemAudioExtender

## Automated checks

Run the following on an Intel or Apple Silicon Mac with macOS 14.2 or newer and Xcode Command Line Tools.

```sh
./Scripts/build.sh
./Scripts/test.sh
codesign --verify --strict dist/SemAudioExtender.app
```

The build produces a locally signed universal app with arm64 and x86_64 executables. Signature verification checks the local bundle's integrity. The test scripts use synthetic audio and simulated outputs.

| Suite | Coverage |
| --- | --- |
| [Engine](Tests/EngineTests.c) | Filter response at 44.1, 48 and 96 kHz, gain limiting, mute, mono, delay, clock drift, buffer recovery, shutdown and acoustic offset estimation |
| [Profiles](Tests/ProfileTests.swift) | Device-pair settings, saved profiles, migration and system volume handling |
| [Localization](Tests/LocalizationTests.swift) | Language selection, regional variants and English fallback |

On Apple Silicon with Rosetta installed, run `TEST_ARCH=x86_64 ./Scripts/test.sh` to exercise the Intel binaries. Verify playback and microphone calibration separately on physical Intel hardware.

## Checking the drag-and-drop installer

The DMG uses a Finder window with the app on the left and a link to Applications on the right. The packaging tools run on the build Mac only. With Python 3 installed, run the following from the repository root.

```sh
python3 -m venv .build/dmg-tools
.build/dmg-tools/bin/python -m pip install -r Scripts/dmg/requirements.txt
./Scripts/package.sh preview
```

The preview uses an ad hoc signature and a separate `-preview.dmg` filename. The script runs the tests, builds the app, creates a compressed read-only image, mounts it, verifies the app signature and checks the installer resources. Compare the printed SHA-256 digest with the release asset.

For official releases, the maintainer runs `./Scripts/package.sh release` with `DEVELOPER_ID_APPLICATION` set to the signing identity and `NOTARY_PROFILE` set to a notarytool keychain profile. This mode signs the app with hardened runtime, signs the image, submits it to Apple, staples the ticket and checks Gatekeeper before exporting the final DMG.

## Checks with real devices

Record the Mac model, macOS version, connection types, device models, sample rates and observed offset. Omit serial numbers, device UIDs and private audio from public reports.

1. **Start and stop.** Launch with capture off. Select two devices, enable playback and grant capture permission. Check that the original audio is heard once on each output. Disable routing and quit while playing music. Check the current macOS output for stuttering, accelerated playback or residual audio on the other speaker.
2. **Full Range.** Try a MacBook and soundbar, then two Bluetooth speakers if both remain available. Mute each output separately. Listen for both vocals and bass on each. Check the master level and the Mac volume keys with Follow macOS Volume on and off.
3. **Auto Sync.** Use speakers audible to the built-in microphone. Compare the same percussive passage before and after measurement. Repeat three times and record each offset. Swap primary and secondary and check the sign. Cancel during playback and confirm the previous mix returns.
4. **Failure paths.** Try microphone denial and an inaudible speaker. Check that the prior offset survives. Use Test Sound and both 1 ms controls, including at the range limits.
5. **Bass Boost.** Start at 200 Hz and +1 dB. Listen to the secondary alone, vary cutoff and check mono and protection. Confirm the primary retains the full mix. Compare Auto Sync in both modes.
6. **Recovery.** Open **Settings → Diagnostics** and monitor the readings over a long session. Disconnect a speaker, reconnect it, sleep and wake the Mac, and change sample rate. Check the default output while the pair is unavailable and verify recovery afterward.
7. **Preferences.** Save two profiles for a pair, switch between them, relaunch and check the saved values. Test language switching and launch at login. Confirm capture starts off.

These checks depend on the actual room, hardware and Bluetooth connection. The [README](README.md) screenshots illustrate the controls using example values.
