# PlayCover Endfield DualSense HD Rumble

**PlayTools implementation for Arknights: Endfield on Apple Silicon Macs.** This fork sends Wwise Motion haptics from the iOS game to a PS5 DualSense over Bluetooth.

**[Start here for installation, supported versions and troubleshooting](https://github.com/dandelion711/PlayCover-Endfield-DualSense-HD-Rumble#readme)**

The matching PlayCover fork builds both repositories, bundles the macOS writer and starts it when the game launches. Building PlayTools alone leaves out that step. The standalone `Endfield.command` is a legacy test launcher that expects an earlier local installation. Use the PlayCover library for normal play.

## How an impact reaches the controller

1. [EndfieldMotion.m](PlayTools/Haptics/EndfieldMotion.m) checks the bundle ID, opt-in settings and required Unity and Wwise methods. The iOS game removes its touch haptics output when controller mode starts. The adapter requests an indexed Wwise Motion output through Unity. [EndfieldPlayer.h](PlayTools/Haptics/EndfieldPlayer.h) assigns Player 1 to a lone unassigned DualSense.
2. [The haptics hooks](PlayTools/Haptics/PlayHapticsHooks.m) let ordinary feedback cover the first cue. Once waveform playback is ready, the ordinary player stays idle so its commands cannot cancel waveform output.
3. [EndfieldPCM.h](PlayTools/Haptics/EndfieldPCM.h) filters the signed 48 kHz mono motion signal and converts it to 3 kHz. Both grips get the same samples. This path uses authored vibration data, independent of the music and dialogue mix.
4. [EndfieldStream.h](PlayTools/Haptics/EndfieldStream.h) sends timestamped blocks through a local socket. [The macOS writer](Tools/DualSense/sender.c) sends 64 frames per Bluetooth HID report. A 6 ms timing margin helps absorb uneven arrivals without delaying every report by another 6 ms.

All versions of `com.gryphline.endfield.ios` are eligible. The adapter skips capture if required methods are missing. Only **Endfield 1.7.2** has been tested in gameplay with a standard Bluetooth DualSense. Future changes to method signatures or motion data can break playback. Calling game audio methods carries stability and account risk. Other games can use the general iOS feedback hooks, with no guarantee of waveform support.

## Run the checks without a controller

From this repository on macOS with Xcode installed, run

```sh
set -e
out=$(mktemp -d)
for test in pcm drain sender path; do
  xcrun clang -O2 -Wall -Wextra -Werror "Tests/Haptics/$test.c" \
    -framework IOKit -framework CoreFoundation -o "$out/$test"
  "$out/$test"
done
xcrun clang -fobjc-arc Tests/Haptics/player.m -framework GameController \
  -framework Foundation -o "$out/player"
"$out/player"
zsh Tests/Haptics/game-mode.zsh
xcrun swiftc Tests/Haptics/main.swift PlayTools/Haptics/EndfieldEnvelope.swift \
  PlayTools/Haptics/PlayCoreHapticsProxy.swift PlayTools/Haptics/PlayHapticsEngineRunner.swift \
  -o "$out/controller"
"$out/controller"
```

These tests cover conversion, draining the capture queue, writer timing, long socket paths, player assignment, Game Mode attribution and native fallback. They cannot confirm what a person feels.

## Further reading and credits

- [Endfield investigation and timing results](docs/endfield-dualsense-audit.md) records the experiments in order. Commit IDs in this historical notebook refer to the development checkout. The public branch includes a consolidated implementation.
- [MacGameFix](https://github.com/MathiasKowoll/MacGameFix) provided the Bluetooth report layout reference.
- Forked from [PlayCover/PlayTools](https://github.com/PlayCover/PlayTools). See [upstream documentation](UPSTREAM.md) and the [AGPLv3 license](LICENSE).
