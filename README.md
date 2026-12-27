# MacCast

Shows your Mac's screen and sound on an Android TV over your home network, at up to 1080p and 60 frames a second.

There are two apps:

- **`mac/`**: the sender, a small Mac app (Swift, macOS 14 or later, Apple silicon)
- **`tv/`**: the receiver, an Android TV app (Java, Android 8 or later)

It was made for one TV, a TCL with Android 9. Other TVs may work but are not tested.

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

## How it works

| Step | How |
|---|---|
| Capture | ScreenCaptureKit, 60 fps |
| Encode | Hardware HEVC with low-latency rate control, 3 to 20 Mbps |
| Send | One TCP connection, AES-GCM with a new key for each session |
| Decode | Hardware MediaCodec |
| Show | One frame per screen refresh, with a few spare frames to hide Wi-Fi stalls |

Delay is about 100 ms on the TV it was made for.

Things that turned out to matter:

- macOS captures app-drawn motion at 30 fps unless something drawn by the system is also moving. `KeepAlive.swift` runs a tiny animation in a screen corner to prevent this.
- The TV's decoder holds a frame until more data arrives, so the sender repeats the last frame when the screen stops changing.
- Opening Control Center makes the Mac look for AirPlay devices. For about 10 seconds its Wi-Fi keeps leaving the channel for almost 100 ms at a time. The TV hides most of this by keeping more spare frames, which adds delay for a while.
- Spare frames are added or dropped while the picture is still, when nobody can see it.
- The TV app turns Bluetooth off while casting if nothing is paired, and back on afterwards. Bluetooth shares the 2.4 GHz radio with Wi-Fi.

## Measure

```bash
MacCast.app/Contents/MacOS/MacCast --screen 40 --host TV_ADDRESS --trace trace.csv
python3 tools/trace.py trace.csv
```

`--test 40 --heavy` sends a scrolling test page instead of the screen. `tools/motion.swift` draws moving stripes.

The Mac app writes speed figures for the latest session to `~/Library/Logs/MacCast.log`. The file never grows beyond 1 MB and holds no picture or sound.
