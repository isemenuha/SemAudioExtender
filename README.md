<p align="center">
  <img src="Sources/Assets/SemAudioExtender.png" width="128" height="128" alt="SemAudioExtender icon with a yellow waveform splitting into two outputs on a violet background">
</p>

# SemAudioExtender

**Play audio through two devices at once on macOS.** Mix and match your Mac’s built-in speakers, wired devices, and Bluetooth devices in any supported combination.

Adjust each output’s volume independently, use **Auto Sync** to correct the delay between them, or turn on **Bass Boost** to send only low frequencies to the second device.

**Intel and Apple Silicon · macOS 14.2+ · No extra audio drivers required**

[Download for macOS](https://github.com/isemenuha/SemAudioExtender/releases/latest) · [Quick start](#quick-start) · [Device compatibility](#device-compatibility) · [Privacy](#privacy) · [Source review](#source-review)

<p align="center">
  <a href="https://www.youtube.com/shorts/XWqPXDaN4fI">
    <img src="docs/images/youtube-demo.png" width="216" alt="Watch SemAudioExtender play audio through MacBook speakers and a Bluetooth soundbar on YouTube">
  </a>
  <br>
  <a href="https://www.youtube.com/shorts/XWqPXDaN4fI"><strong>▶ Watch the 52-second demo on YouTube</strong></a>
</p>

## Full Range — play the same audio on both devices

Use **Primary** and **Secondary** to balance the two outputs. **Master** adjusts both together. Save the volume levels and timing as a profile for that pair.

<img src="docs/images/full-range.png" width="400" alt="Full Range with independent volume controls for MacBook speakers and a Bluetooth soundbar">

## Auto Sync — automatic delay correction for both playback modes

Click **Auto Sync…** to play short tones through each speaker in turn. Your Mac’s built-in microphone measures when the tones arrive. The app delays the faster output, then restores your listening levels.

<img src="docs/images/auto-sync.png" width="400" alt="Auto Sync applying a 142 ms delay to the primary output">

In this example, the soundbar plays **142 ms** later than the MacBook. Auto Sync adds 142 ms to the MacBook output. Use **Test Sound** and the **− / +** buttons to fine-tune the offset in 1 ms steps, up to 1,000 ms in either direction.

## Bass Boost — use a second speaker as a subwoofer

The primary output keeps the full mix. A low-pass filter sends only the low frequencies to the secondary output. For example, a soundbar can add bass while your MacBook speakers keep playing the vocals and high notes.

<img src="docs/images/bass-boost.png" width="400" alt="Bass Boost with a 200 Hz cutoff and 1 dB gain">

The defaults are **200 Hz** and **+1 dB**. Lower **Cutoff** if you hear vocals from the second speaker. Adjust **Gain** to change the bass level. The controls cover 40–1,000 Hz and 0–6 dB.

*Screenshots show example devices and settings.*

## Quick start

1. Open the DMG, drag **SemAudioExtender** to **Applications** and launch it from there. If macOS can’t verify the app on first launch, go to **System Settings → Privacy & Security** and click **Open Anyway**.
2. Click the waveform icon in the menu bar. Choose **Primary** and **Secondary** under **Audio Outputs**.
3. Choose **Full Range** for the same mix on both devices. New pairs start in **Bass Boost**.
4. Turn on the switch at the top and allow system audio capture when macOS asks.
5. Set both devices to a comfortable hardware volume. Click **Auto Sync…** and allow microphone access. The test tones bypass the app’s mute and volume controls.

**Follow macOS Volume** is on by default. When the default output reports its volume, the Mac volume keys adjust both outputs together. Use **Save Profile…** to save multiple setups for the same pair.

Turn off the switch or choose **Quit** to return to regular macOS playback. **Settings…** includes launch at login and interface language. Capture starts off at launch.

⭐ If you find SemAudioExtender useful, support the project by giving it a star on GitHub.

## How does it compare to Audio MIDI Setup?

Apple’s [Multi-Output Device](https://support.apple.com/guide/audio-midi-setup/ams7c093f372/mac) plays the same audio through several devices. With SemAudioExtender, you pick two outputs in the menu bar. If one speaker sounds late, **Auto Sync** uses the built-in mic to measure the gap and delay the faster speaker. **Bass Boost** lets you send just the low frequencies to the second device.

## Device compatibility

SemAudioExtender supports physical audio outputs including built-in speakers, USB audio interfaces, Bluetooth speakers, HDMI and DisplayPort displays with audio.

- **Two Bluetooth devices** can play together if your Mac keeps both outputs active.
- **Wired speakers** plugged into the headphone jack can replace the built-in output on some Macs. A USB audio adapter can provide a separate output.
- **Multichannel devices** use mono or the first two channels. Virtual and aggregate outputs are excluded. Some protected content may be silent.

### If the speakers still sound out of sync

- **Auto Sync cannot hear one speaker.** Turn up the speaker itself and try again. If needed, move it closer to the Mac and retry in a quiet room. A weak or inconsistent measurement leaves your existing offset in place.
- **No built-in microphone.** Use **Test Sound**. Move **Offset** right if the secondary speaker is late, or left if the primary is late.
- **The echo came back.** Bluetooth buffering can change after reconnection. Run Auto Sync again, then fine-tune at your listening position. Aligning the speakers adds delay to the faster device and can affect lip sync with video.

## Updates

The app checks GitHub Releases daily. Open **Settings** to check manually or turn off automatic checks. When an update is available, click **Download Update**. The app checks the file size and SHA-256 digest against the GitHub release.

Click **Quit and Open DMG** when you’re ready to stop playback. Drag SemAudioExtender into Applications, choose **Replace**, then reopen it. If macOS asks for approval again, go to **System Settings → Privacy & Security** and click **Open Anyway**.

## Privacy

System audio capture routes sound to the selected outputs. Microphone access is used only for Auto Sync. Calibration samples are processed in memory. Audio stays on the Mac. Update checks and downloads connect to GitHub without sending audio or device profiles. The app saves device preferences and profiles locally and contains no telemetry.

## Source review

The source is available for inspection under the [SemAudioExtender Source-Available License](LICENSE). You may build and test an unmodified copy locally for review. Reuse in other projects and redistribution require permission, subject to the exceptions in the license.

With Xcode Command Line Tools installed on your Mac, run these commands from the repository root.

```sh
./Scripts/build.sh
./Scripts/test.sh
open dist/SemAudioExtender.app
```

The build script creates an ad hoc signed app for local review. See the [audio architecture](ARCHITECTURE.md) and [test guide](TESTING.md).
