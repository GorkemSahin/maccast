<p align="center"><img src="art/icon.png" width="120" alt="MacCast icon"></p>

# MacCast: cast your Mac screen to Android TV at 60 fps

MacCast mirrors a Mac's screen and sound to an Android TV over your home network, at up to 1080p and 60 frames a second.
It is a small open source alternative to AirPlay and Chromecast screen mirroring, made for watching video without stutter.
No account, no cloud and no HDMI cable.

- **Smooth.** Real 60 fps, with a 400 ms buffer that hides Wi-Fi stalls in Film mode.
- **Sound in sync.** System sound plays on the TV, matched to the picture.
- **Low delay when you need it.** Fast mode is about 100 ms behind.
- **Light on the Mac.** The video chip does the encoding (hardware HEVC through VideoToolbox).
- **Private.** The stream is encrypted and stays on your network.

There are two apps, and you build both yourself:

- **`mac/`**: the sender, a small Mac app (Swift, ScreenCaptureKit, macOS 14 Sonoma or later, Apple silicon)
- **`tv/`**: the receiver, an Android TV app (Java, MediaCodec, Android 8 or later)

It was made for one TV, a TCL with Android 9 and a Realtek chip. Other Android TV and Google TV devices may work but are not tested.

## Build

You need the Xcode Command Line Tools, a JDK, `adb`, and the Android SDK (build tools and one platform).

```bash
./tv/build.sh
./mac/build.sh
```

The first build makes two private things on your machine: a random pairing key and local signing identities.
They are in `.gitignore`.

> **Do not share the built apps.** Both contain your pairing key. Anyone with the key and access to your network could cast to your TV.
> Build both apps from the same folder, or the keys will not match.

## Install

1. Turn on network debugging on the TV, then:
   ```bash
   adb connect TV_ADDRESS:5555
   adb install -r MacCast.apk
   ```
2. Turn network debugging off again.
3. Copy `MacCast.app` to your Applications folder.
4. Open MacCast on the TV and on the Mac, and press **Start**. macOS asks for Screen Recording and Local Network permission.

With MacCast open on more than one TV or projector, choose one next to **Device** in the Mac window. The Mac remembers it. The names come from the settings of each TV. Install the same `MacCast.apk` on all of them.

## How it works

| Step | How |
|---|---|
| Capture | ScreenCaptureKit, 60 fps |
| Encode | The Mac's video chip, HEVC, up to 25 Mbps |
| Send | One TCP connection, AES-GCM with a new key for each session |
| Decode | Hardware MediaCodec |
| Show | At 60: one frame per screen refresh, with a few spare frames to hide Wi-Fi stalls. At 30: each frame stays as long as it did on the Mac |

There are two modes:

- **Film** keeps an extra 400 ms of video on the TV and holds the sound back to match. Best for watching. Delay is about 500 ms.
- **Fast** keeps delay low, about 100 ms on the TV it was made for.

You can also choose 720p or 1080p, and 30 or 60 frames a second. `mac/Quality.swift` holds these choices and every limit that follows from them.

**Cast > Motion Test on TV** shows two moving blocks, one at 60 and one at 30 frames a second. If both look the same, the TV is not really showing 60.

## Why Mac to TV casting stutters, and what fixed it

These may help if you write something similar:

- macOS captures app-drawn motion at 30 fps unless something drawn by the system is also moving. `KeepAlive.swift` runs a tiny animation in a screen corner to prevent this.
- The TV's decoder holds a frame until more data arrives, so the sender repeats the last frame when the screen stops changing.
- Opening Control Center makes the Mac look for AirPlay devices. For about 10 seconds its Wi-Fi keeps leaving the channel for almost 100 ms at a time. The TV hides most of this by keeping more spare frames, which adds delay for a while.
- Spare frames are added or dropped while the picture is still, when nobody can see it.
- The encoder must be the video chip. On an M1 at 1080p60, the whole Mac used about 4.5 W with it, and 16 to 20 W with a software encoder.
- Low-latency rate control limits picture quality at high bitrates. Film mode does not need it, so it uses the normal hardware encoder.
- The TV took the 60 fps stream for a 24 fps film. See [below](#hevc-from-videotoolbox-looks-like-24-fps-on-the-tv).
- At 30 fps the TV composed the screen only now and then, and frames stayed for 1 or 3 refreshes instead of 2. `Pulse.java` makes it compose on every refresh.
- Android starts to play sound only when its buffer is full. `AudioOut.java` makes the buffer small until sound begins, or some sessions would stay silent.
- The TV app turns Bluetooth off while casting if nothing is paired, and back on afterwards. Bluetooth shares the 2.4 GHz radio with Wi-Fi.

## HEVC from VideoToolbox looks like 24 fps on the TV

**What you see:** motion is juddery, like a game at a low frame rate. Yet every counter says 60 fps with no dropped frames, on the Mac and in Android's own display record (`dumpsys SurfaceFlinger --latency`).

**Cause:** Apple's hardware HEVC encoder does not write the frame rate into the stream, even with `ExpectedFrameRate` and frame durations set. The TV's Realtek decoder then assumes 24 fps. H.264 from the same Mac was read correctly as 60.

**Check it on your TV** while casting. The exact words depend on the chip maker:

```bash
adb logcat -d | grep media-info
```

| | The TV's log |
|---|---|
| Before | `media-info: 1728/1080, scan=0, rate=24000/1000` |
| After | `media-info: 1728/1080, scan=0, rate=60000/1000` |

**Fix:** `mac/FrameRate.swift` adds the timing fields to the sequence header (SPS) of each key frame: `vui_timing_info_present_flag = 1`, `vui_num_units_in_tick = 1`, `vui_time_scale = 60`. Setting `MediaFormat.KEY_FRAME_RATE` on the TV was not enough; the log still said 24.

**What is not proven:** what the video chip does with the wrong rate cannot be measured from Android. The judder was gone, judged by eye, in the version that added this.

## Questions

**The video looks choppy or juddery on the TV, but the frame rate says 60.** Use Film mode and run the motion test. MacCast already tells the TV the frame rate, which was the main cause on the TV it was made for.

**Does it work with an Intel Mac, Windows or Linux?** No. The build is for Apple silicon Macs only.

**Can it show Netflix and other protected video?** Do not count on it. macOS usually shows protected video as black in any screen capture.

**Does it cast in 4K or HDR?** No. 1080p is the most.

**Is there a ready-made download?** No. Each build contains its own private pairing key.

## Measure

```bash
MacCast.app/Contents/MacOS/MacCast --screen 40 --host TV_ADDRESS --trace trace.csv
python3 tools/trace.py trace.csv
```

Add `--film`, `--height 720`, `--fps 30` or `--codec h264` to measure other settings.

`--test 40 --heavy` sends a scrolling test page instead of the screen. `tools/motion.swift` draws moving stripes.

`tools/PacerTest.java` checks the 30 fps timing on a computer, without a TV.

The Mac app writes speed figures for the latest session to `~/Library/Logs/MacCast.log`. The file never grows beyond 1 MB and holds no picture or sound.

## License

[MIT](LICENSE)
