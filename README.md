<p align="center">
  <img src="Sources/Assets/SemAudioExtender.png" width="96" alt="SemAudioExtender app icon">
</p>

# SemAudioExtender

**Play audio through two speakers at once on your Mac.** Choose both outputs in the menu bar, then click **Auto Sync**. Your Mac’s built-in microphone measures the delay between the speakers so the app can bring them into sync.

Keep your MacBook speakers playing alongside a Bluetooth soundbar, or use the soundbar just for bass. You can also pair two Bluetooth speakers if macOS can play through both independently.

**Apple Silicon · macOS 14.2+ · No extra drivers or manual Audio MIDI Setup required**

[Mac releases](https://github.com/isemenuha/SemAudioExtender/releases) · [Quick start](#quick-start) · [Device compatibility](#device-compatibility) · [Privacy](#privacy) · [Source review](#source-review)

## Full Range — play the same mix on both speakers

<img src="docs/images/full-range.png" width="400" alt="Full Range selected with MacBook Pro Speakers and a Bluetooth soundbar, independent volume controls and Follow macOS Volume enabled">

I built SemAudioExtender because I like the clear mids and highs of my MacBook speakers. I wanted to keep them playing when I connected a soundbar.

Choose **Full Range** and adjust **Primary** and **Secondary** until the two speakers sound balanced. Use **Master** to turn them up or down together. Save the balance and timing as a profile for that pair.

## Auto Sync — correct Bluetooth speaker delay

If one drum hit sounds like two taps, click **Auto Sync…**. Music fades while each speaker plays short tones in turn. The app measures the difference in arrival times, delays the faster speaker and restores your listening levels.

<img src="docs/images/auto-sync.png" width="400" alt="Auto Sync example showing a 142 ms delay applied to the primary output, with one-millisecond adjustment buttons">

Here the soundbar lags by **142 ms**, so Auto Sync delays the MacBook by the same amount. Use **Test Sound** and the **− / +** buttons to fine-tune by 1 ms from your seat. The offset ranges from −1,000 to +1,000 ms.

## Bass Boost — use a second speaker as a subwoofer

Keep the full stereo mix on your primary speakers and send a low-pass filtered signal to the secondary output. A bass-capable Bluetooth speaker or soundbar can act as a subwoofer while voices and cymbals stay clear on the MacBook.

<img src="docs/images/bass-boost.png" width="400" alt="Bass Boost controls showing a 200 Hz cutoff, 1 dB gain, optional mono and protection below 35 Hz">

Bass Boost defaults to **200 Hz** and **+1 dB**. If you hear too much of the vocal through the soundbar, lower **Cutoff**. If the bass feels thin, raise the cutoff a little before increasing **Gain**. The controls cover 40–1,000 Hz and 0–6 dB. The result depends on how low your speaker can play.

*Screenshots show the English app interface with example devices and settings. The measured offset varies by setup.*

## Quick start

1. Open the official disk image, drag **SemAudioExtender** to **Applications** and launch it. Look for the waveform icon in the menu bar.
2. Connect both devices. In **Audio Outputs**, choose a **Primary** and a **Secondary** output. Choose **Full Range** for two full-range speakers. New pairs start in **Bass Boost**.
3. Turn on the switch at the top and allow system audio capture when macOS asks. Play some music and set a comfortable level on each device.
4. For automatic alignment, click **Auto Sync…** and allow microphone access. Both speakers must be audible to the built-in microphone. The capped test tones bypass the app’s mute and volume controls. Set a comfortable hardware volume first.
5. Choose **Save Profile…** to name a setup. You can save several profiles for the same pair and switch between them from the menu bar.

**Follow macOS Volume** is on by default. When the default output reports its volume, the Mac volume keys adjust both outputs together. The app also remembers the last settings for each pair.

Turn off the switch or choose **Quit** to return to regular macOS playback. You can enable launch at login and choose an interface language in **Settings…**. Audio capture starts off even at login.

## Device compatibility

| Setup | What to check |
| --- | --- |
| MacBook speakers + Bluetooth soundbar | Select the MacBook as Primary to keep its full range in either mode. |
| Two Bluetooth speakers | Both must remain connected and available as separate, active Core Audio outputs. Pairing alone does not guarantee simultaneous playback. |
| USB audio interface + HDMI display | Both devices must expose audio outputs. The app uses mono or the first two channels. |
| Built-in speakers + wired speaker | On some Macs, plugging into the headphone jack replaces the built-in output. A USB audio adapter can provide a separate output. |

The selectors target physical outputs. Virtual and aggregate devices are excluded. Both outputs receive the same system audio stream. Some protected content may be silent.

### If the speakers still sound out of sync

- **Auto Sync cannot hear one speaker.** Turn up the speaker itself and try again. If needed, move it closer to the Mac and retry in a quiet room. A weak or inconsistent measurement leaves your existing offset in place.
- **No built-in microphone.** Use **Test Sound**. Move **Offset** right if the secondary speaker is late, or left if the primary is late.
- **The echo came back.** Bluetooth buffering can change after reconnection. Run Auto Sync again, then fine-tune at your listening position. Aligning the speakers adds delay to the faster device and can affect lip sync with video.

## Share your setup

Tried two Bluetooth speakers? [Open a GitHub issue](https://github.com/isemenuha/SemAudioExtender/issues/new) with the two models, your macOS version, the offset Auto Sync found and whether the speakers stayed in sync after reconnecting. This helps other Mac owners check their setup.

If SemAudioExtender helped you put a spare speaker to use, **star this repository** to save it for later.

## Privacy

System audio capture routes sound to the selected outputs. Microphone access is used only for Auto Sync. Calibration samples are processed in memory. Audio stays on the Mac. The app saves device preferences and profiles locally and contains no telemetry.

## Source review

The source is available for inspection under the [SemAudioExtender Source-Available License](LICENSE). You may build and test an unmodified copy locally for review. Reuse in other projects and redistribution require permission, subject to the exceptions in the license.

With Xcode Command Line Tools installed on an Apple Silicon Mac, run these commands from the repository root.

```sh
./Scripts/build.sh
./Scripts/test.sh
open dist/SemAudioExtender.app
```

The build script creates an ad hoc signed app for local review. See the [audio architecture](ARCHITECTURE.md) and [test guide](TESTING.md).

Created by **Ivan Semenukha** · Tech enthusiast
