# Endfield on PlayCover and Bluetooth DualSense haptics

Investigation date 2026-12-12 · Endfield iOS 1.7.2 (build 0) · Apple silicon

## Decision

Keep the working [Phase 2 Bluetooth route](#phase-2-bluetooth-implementation). With **PlayCover DualSense**, use the Haptics tab to opt in and launch Endfield through the app library. The bundled session helper starts and stops automatically. The standalone [Endfield.command](../Tools/DualSense/Endfield.command) instructions below describe the earlier test installation. That launcher requires its own saved framework and helper and can replace the installed framework. Do not run both launchers together. The user confirmed punchy gameplay vibration after isolating Apple's player from the active waveform path. The indexed Wwise Motion output supplies signed **48 kHz mono** vibration. The converter sends the same waveform to both handles. This output contains no authored left/right separation.

The sections below are chronological. The [Game Mode and latency results](#game-mode-and-latency) describe the current writer. Earlier timing targets and handoff attempts are retained for comparison.

## Original static diagnosis

The strongest explanation for the short engine sessions is that the game creates a phone output at startup, then removes it on input or device changes without obtaining a usable replacement for the DualSense. This is a prediction from the compiled default paths. No new gameplay session or runtime route trace was collected. A silent game mix, an override, or a proxy failure can also produce the observed log.

## What was tested

- The existing 32-line proxy-on log contains three 30-second continuous player creations. Engine lifetimes were about 0.50, 12.53 and 0.20 seconds. It has no logged successful backing-player starts or nonzero parameter updates. Only the earlier report supplies the proxy-off run. The installed game preference was `controller_motion = 1`. Its change handler sets volume type 6 to 1 for nonzero and 0 for zero. This does not select an output device.
- A temporary native macOS harness used the connected Bluetooth DualSense, player index 0, default locality. The first pulse used a real Game Controller engine and player. The second used the current `PlayCoreHapticsProxy.swift` and `PlayHapticsEngineRunner.swift` with a small bridge substitute for selection, settings and logging. Both used a 30-second continuous event at intensity 1, a pre-start zero command, immediate start, a dynamic value of 0.85 for about 220 ms, then zero and stop. The user felt **both pulses in two runs**. This verifies physical playback outside Endfield. The test bypassed the injected Objective-C hooks, actual bridge lifecycle, game routing and Catalyst host. It did not measure timing fidelity.
- With no runner supplied, a proxy start returned normally without a player-start trace. With a runner, the proxy reported players finished about 224–225 ms before the test requested stop. These are reproduced failure modes.
- The supplied MacGameFix `test_mixer.c` was rebuilt against the local edited `dualsense_bt.h` with isolated temporary socket paths. A synthetic motion stream plus a speaker stream yielded 52 packets, 1,560 stereo frames, peak 63/127 and zero silent packets after warmup. The test ended at a local socket. It did not exercise Bluetooth HID, the supplied prebuilt binaries or Endfield.

## Why the middleware matters

The app links GameController and CoreHaptics. CRI Atom and vibration-related strings are present. The specific code constructing the observed 30-second carrier references the source path ending in `Wwise/SDK/source/SoundEngine/Plugins/Sinks/AkMotionSink/AppleCommon/AkMotionSink.mm`. The allocation refers to the Wwise 2023.1 tree. The managed call chain supplies the literal `Wwise_Motion` to `Device.AddOutput` and then `AkSoundEngine.AddOutput`. Those links identify the observed path much more strongly than SDK symbol names. They do not rule out other uses of CRIWARE.

The following locations are unslid addresses in the inspected arm64 UnityFramework. They are evidence for this build only. Managed method names were mapped from IL2CPP metadata v29 through the code generation modules. Objective-C calls were identified from selector references and framework bindings. Branches to optional runtime overrides exist.

| Location | Compiled behavior |
|---|---|
| `0x3cfd094` and `0x3cfd378` | AudioGamePadManager initializes cached device IDs to −1, then selects mobile motion. |
| `0x3cfe59c` | `_AddIosMotion` sets a Wwise state and adds `Wwise_Motion` with device value `0x80000000`. It stores the output handle separately from the cached controller ID. |
| `0xf9dab54–0xf9dabe4` | Wwise separates the resident flag from the device ID. Zero takes the phone capability and engine path. A nonzero ID selects a controller by comparing ID minus one to its player index. |
| `0xf9dada8–0xf9daefc` | Wwise enumerates controllers, checks localities and requests the default controller engine. The player-index conversion helper at `0xf97c024` adds one. No direct arm64 branch to the managed iOS conversion wrapper at `0x11e3394` was found. Indirect calls remain possible. |
| `0x3cfeadc` and `0x3cfecd0` | On the normal input-change branch, keyboard removes output, touch removes and adds iOS motion, controller removes and tries to restore cached outputs. A cache of −1 prevents restoration. Cloud, forced-route and input-change guards can alter this. |
| `0x3cfe39c`, `0x3d00338`, `0x3d0071c` | Joystick refresh can remove outputs and reset the caches. The PS5/PS4 branch starts a Sony handle retry. The default iOS lookup returns −1 and the inlined search sets that invalid handle and tests for a positive value. The code for adding Sony outputs exists, but this path cannot normally reach it. |
| `0xf9db014–0xf9db044`, `0xf9db098` | Builds the 30-second continuous event at intensity 1 and can start the engine in resident mode even in silence. No player start is implied. |
| `0xf9db958`, `0xf9db490` | Takes absolute sample values, applies gain, accumulates window peaks and clamps them. An idle player needs positive signal to enter playback. |
| `0xf9db5a8–0xf9db714`, `0xf9db7bc–0xf9db884` | Sends an initial zero intensity **before** player start, registers for completion, then sends timed batches of intensity controls. The completion block at `0xf9dba60` changes the sink state. No independent left/right PCM or sharpness control is visible here. |

[Audiokinetic's motion integration guide](https://www.audiokinetic.com/en/public-library/2025.1.12_9287/?id=integrating_elements_motion.html&source=SDK) describes the iOS device selection and resident mode. The documentation available for comparison was newer than the binary. The branches above independently establish the behavior in this build. [GRYPHLINE's controller FAQ](https://endfield.gryphline.com/en-us/news/1331) excludes Bluetooth vibration for DualSense outside PS5 in its stated configuration. The game's [Homecoming update notes](https://endfield.gryphline.com/en-us/news/5200) document mobile vibration on specific attacks. Neither source proves the active route in a PlayCover session.

## Problems in the current proxy

1. **Silent failures.** In `PlayCoreHapticsProxy.swift:626–671`, logging comes after guards. The player is created lazily and the runner catches engine and player errors. The hook in `PlayHapticsHooks.m:236–246` logs external engine creation only. The capability log precedes spoofing. Some paths use NSLog alone. The file is rate-limited and recreated at initialization. Missing lines cannot prove that the game never called a method.
2. **Lost initial state.** The first zero is ignored because there is no backing player before start. Preserve pre-start parameters in order or prepare a real player earlier. Losing the zero risks an initial burst. It does not by itself explain silence.
3. **False completion.** Lines 418–440 report engine success without checking hardware, invoke the finished handler immediately on a queue and ignore its action. Wwise can return to its ready state while a carrier is still playing. Proxy stop also leaves player shutdown unmanaged. Prefer real engine lifecycle callbacks and tie cached players to the current controller and engine generation.
4. **Intensity scaling.** Event intensity and its dynamic multiplier are both scaled. At a 50% setting, a unit event and unit control can produce 25% effective intensity. Apply gain once. This does not explain the recorded 100% setting. A 35 ms minimum duration cannot help a 30-second event.

Apple documents [controller localities](https://developer.apple.com/videos/play/wwdc2020/10614/), [dynamic intensity](https://developer.apple.com/documentation/corehaptics/updating-continuous-and-transient-haptic-parameters-in-real-time) and [player completion](https://developer.apple.com/documentation/corehaptics/chhapticengine/notifywhenplayersfinished(finishedhandler:)).

## Next experiment and stopping rule

1. Log at entry, before any guard. Count player starts, pre-start zeros, nonzero updates, maximum values and relative times, real engine creation, errors, stops and completions. Include a monotonic timestamp and an engine/player identifier. Aggregate frequent updates off the audio thread.
2. Keep Bluetooth connected throughout. Use touch input first, without touching the controller, and repeat an action with known mobile vibration. Switch to controller input and repeat the same action. Switch back to touch. Correlate changes with output removal and actual parameter values. If controller presence alone closes the route, compare against a launch with the controller disconnected and collect source-side counters even without a runner.
3. If the touch route has signal and controller mode loses it, prioritize retaining or restoring the Wwise motion route. Prefer an actual indexed Game Controller output if available. Alternatively preserve phone motion while controlling the game and forward it to the verified runner. Changing only the engine destination cannot keep a removed output alive. If nonzero values already arrive in controller mode, repair proxy lifecycle and parameter delivery first.
4. If no nonzero signal is established even for a verified mobile cue, stop expanding the proxy. Confirm the game-side motion mix and output state before building any new transport.

## Fidelity and the supplied MacGameFix project

The local Wine CoreAudio code takes channels 3 and 4 of an existing four-channel stream, filters and mixes them to signed 8-bit stereo at 3 kHz, then sends `MGFH` datagrams. The separate Wine bus component owns Bluetooth reports. The edited source has a shared mixer per pad. The supplied 0005 patch still describes per-stream render threads. Reapplying it alone would not reproduce the tested mixer.

[MacGameFix's engine documentation](https://github.com/MathiasKowoll/MacGameFix/blob/main/engine/README.md) describes the writer and its 64-frame packets, about 21.3 ms of signal each. [DS4Windows independently documents the Bluetooth PCM path](https://github.com/hbashton/DS4Windows/blob/main/docs/dualsense-bluetooth-audio-haptics.md). That packet span is not an end-to-end latency measurement.

For PlayCover, preserve the game's timed intensity stream first. For waveform fidelity, establish whether a dedicated signed motion stream exists before Apple's Wwise sink reduces it to peaks, and verify its channel count and content. Only then consider a native Bluetooth writer or a version of the game proven to expose dedicated haptic audio. A later resampler cannot recover polarity, frequency detail or stereo separation from the intensity envelope. Ordinary game audio would also introduce music and dialogue into the result.

## Build fingerprints

- UnityFramework SHA-256 `eb5c92fa5f638e63d37295d08a0583f32d6c29d50172574de786160edcea806c`
- global-metadata.dat SHA-256 `3de06a6ee4f48cd920f2dd617f6a7ebb4755ba5308d9ad592b328a06c52def44`

## Phase 1 follow-up on the same build

The earlier diagnosis and source line numbers describe the original implementation, checkpointed at `a81b347`. The proxy changes in `4c54b22` were built in Release, converted to Catalyst and run in Endfield.

- The standalone macOS test in `Tests/Haptics/main.swift` checked single attenuation, explicit failure without a controller, pre-start parameter delivery, native completion after stop and reuse across engine replacement.
- In the first in-game comparison the DualSense remained on Bluetooth. Three short sessions produced no player requests. A fourth session in touch mode produced 10 starts, 10 successful completions and 1,178 delivered parameter batches. Of those, 1,050 had a positive intensity and the peak reached 1.0. The first pre-start value was zero, followed by a pair of controls with a final offset of about 5.33 ms. The player returned no delivery failures. These counters measure software acceptance, not actuator bandwidth.
- The user confirmed physical rumble in touch mode only. The engine closed at the controller transition and the trace showed no replacement during the controller comparison. This supports the input routing diagnosis. It does not isolate which proxy changes were necessary for touch playback because the earlier test did not control for input mode.

## Controller mode and waveform tests

- In `595d8d5`, PlayTools uses the game's Unity audio adapter to request an indexed resident Wwise Motion device after input mode settles. The observed device was `0x80000001` for player index 0. Switching away removed the output. The user confirmed that gameplay impacts matched their timing but felt heavy and indistinct. The game binary was unchanged. This opt-in runtime integration is restricted to the tested bundle and version and carries stability and online account risk.
- In an independent Bluetooth test the user distinguished left and right handle commands. The user reported no distinctive texture for the last two pulses, which differed in both duration and sharpness. This comparison does not establish whether the controller ignores sharpness.
- In `68b24bc`, the optional shaping path lowered the dedicated Wwise output gain to 0.60, emphasized rising edges, reduced sustained intensity and added timed sharpness controls. In-game Wwise returned success for gain, the player accepted shaped updates and 231 of 3,060 positive peak values still reached at least 0.999. Those counts cover the observed play sequence, not a matched comparison with the first build. The user felt no difference. The default is now the original working indexed output. Set `hapticsEndfieldPunch` to true only to repeat that test.
- In `42e9233`, the optional probe queried the actual device layout and invoked Wwise device capture on the indexed handle. With shaping enabled, Wwise reported 48,000 Hz and one channel. Of 5,130,240 samples including menu silence, 74,434 were above +0.0001 and 76,680 below −0.0001. The measured range was −0.6144 to +0.6225 with 335 sign changes ignoring near-zero values. This establishes a bipolar waveform. It does not establish equivalence to any console mix.
- The probe retains aggregate counts only. It uses no ordinary audio output, never clears global capture state and requests a stop when the route is removed, after roughly three active seconds or after 120 seconds per route. The per-app `hapticsEndfieldProbe` flag is disabled by default. The game reads these settings at startup.

### Phase 2 preparation

`591463d` adds a streaming converter in [EndfieldPCM.h](../PlayTools/Haptics/EndfieldPCM.h). It filters the mono signal at 1.2 kHz, decimates by 16, rounds off large peaks and copies the same signed sample to both handle channels. Two successive 512-sample Wwise buffers make one 64-frame block. The filter contributes 2.67 ms of group delay and each block spans 21.33 ms. Neither number measures controller response time. The output is a PCM payload, with no Bluetooth report headers or socket framing.

The standalone [converter test](../Tests/Haptics/pcm.c) passed under AddressSanitizer and UndefinedBehaviorSanitizer. A 150 Hz sine had under one signed-byte unit of peak error relative to the delayed reference. A 3.2 kHz tone fell below quantization after settling. The tests also exercise silence, out-of-range input and split buffers.

### Live conversion results

The first timing run stopped after a 42.7-second gap in the main-thread logs during loading. Only silence had arrived before the gap. In `db05d45` a one-shot marker waits for the first positive player command before starting capture. This deliberately misses the first part of gameplay and avoids measuring loading as gameplay. For a live writer, the first impact needs to be available immediately.

In the corrected run the device was again 48 kHz mono. With no gain override, 375,296 input samples produced 366 complete blocks plus 512 input samples' worth of remaining data. Of these blocks, 141 contained nonzero bytes. The signed output ranged from −125 to +126. The raw input ranged from −5.8454 to +7.4859, with 28,750 samples outside ±1. This explains why peak clamping can discard differences between loud impacts. The two runs used different cues and cannot quantify the gain change's effect. The probe stopped successfully and its launch flag was removed.

After the initial slow poll, 457 data deliveries included one gap longer than a block. The largest gap was 65.2 ms and the largest subsequent batch was 3,584 samples. These are main-thread polling observations, not Bluetooth latency or measured packet losses. A timer in the game's main run loop is unsuitable for pacing a controller. Use a separately clocked output worker with a bounded queue. Count underruns, drop stale blocks and fade to silence on starvation. Evaluate a lower-jitter capture source before adding a large delay to hide occasional stalls. The diagnostic's per-read managed array allocation and first 250 ms poll are unsuitable for continuous playback.

### Deployment and next experiment

The controller route requires `hapticsCoreHapticsProxy` and `hapticsEndfieldMotion` enabled in the per-app settings. The latter is opt-in. Leave `hapticsEndfieldPunch` and `hapticsEndfieldProbe` absent for normal use. The installed PlayCover launcher can refresh the shared framework from its bundled copy in `PlayTools.installOnSystem()`. Launch the installed Endfield app directly to keep this test build. Restore the prior framework only when the game and PlayCover are closed.

For the next experiment, use an isolated macOS writer and known test waveforms before connecting the game stream. Verify left and right channel order, silence on stop, controller input continuity, recovery from disconnect and the absence of competing Apple rumble writes. Keep the original route available on failure. The supplied Wine bridge is a reference for filtering and pacing. It depends on a separate Wine bus writer and is not a native PlayCover plugin. Never replay queued impacts after a stall. Measure input-to-actuator delay against the original using the same cues.

To claim authored direction, first find an independent spatial source or another motion mix with distinct left and right signals. The observed single channel cannot identify an impact's side. Copying it to both handles preserves the same vibration on each. Spectral splitting would produce a synthetic effect.

## Phase 2 Bluetooth implementation

The [session launcher](../Tools/DualSense/Endfield.command) starts an independent macOS HID writer for the duration of Endfield. It verifies the saved framework and writer, restores the saved framework if the launcher has overwritten it, and backs up any replaced copy in a new folder under `~/Library/Frameworks`. It sets the three per-app flags `hapticsCoreHapticsProxy`, `hapticsEndfieldMotion` and `hapticsEndfieldPCM`. Keep PlayCover closed while starting it. The helper requires one standard Bluetooth DualSense (Sony 054c:0ce6). It opens shared access, leaving controller input to the game. The writer uses an owner-only Unix socket under the game's Caches folder. Only timestamped vibration blocks travel to it. The game reads a one-byte heartbeat from the writer.

For this local install, the signed framework, macOS executable and latest writer log live under `~/Library/Application Support/PlayTools/EndfieldPCM/`. Use `Endfield.command --check` to verify the installed components. Running Endfield directly without a writer keeps the indexed Apple route. To disable the Wwise experiment entirely, remove the two Endfield settings with the game closed. The separately enabled Core Haptics proxy can still serve touch mode.

### Handoff and failure handling

- The first positive intensity arms capture, so the initial effect can be ordinary rumble. Waiting for movement avoids queuing startup silence during long loading stalls. The stream requires the negotiated 48 kHz mono layout. A pinned managed buffer is reused and the converter retains its filter state between batches.
- In the first integrated build a long loading stall left a capture batch unread. The crash report pointed into Unity's UpdateCaptureSampleCount via PlayTools streamData. The queue in this game build cannot safely be counted repeatedly with unread samples. The revised reader processes every batch in bounded chunks, drops old samples on stalls, and permanently disables capture for the session on an incomplete read. A synthetic 43-second batch and short-read failure were tested. Long-term stability remains unproven.
- Once the writer is ready and the first block has been converted, the Wwise resident player keeps its lifecycle and gets zero intensity. If the writer goes away, the next native controls resume. The macOS writer independently paces 64-frame blocks, limits its queue to three, discards stale data older than 65 ms and supplies silence on underrun.
- The [report implementation](../Tools/DualSense/sender.c) follows the Bluetooth packet layout in [MacGameFix's Wine bus patch](https://github.com/MathiasKowoll/MacGameFix/blob/main/engine/patches/wine-11.0/0004-winebus-bluetooth.patch). In the initial version, a 30 ms mode setup delay applied at the beginning of each burst, in addition to capture and buffering time. End-to-end timing has not been measured.
- A standalone test confirmed the left low tone, right high tone and descending sweep. In the initial gameplay test after fixing the crash, 258 nonzero reports were accepted but the user felt only the initial ordinary rumble. Reopening the Apple player at zero reproduced a missing tone outside the game. Reasserting PCM mode before each new burst restored all four tones in that test. This is why report counts alone are insufficient evidence of physical playback.

### What the physical test established

With the burst handoff fix, the user confirmed much punchier vibration but also muffled and truncated effects. In that session the game delivered 1,527 blocks, including 501 non-silent blocks. The writer logged 484 successful waveform reports, 379 of them non-silent. It discarded 160 blocks including silence and emitted 70 empty-queue reports. The non-silent count difference was 122 blocks, roughly 24%. This is evidence of incomplete delivery before the radio. It cannot tell us which touches the user felt, and it is not a measured Bluetooth packet-loss rate.

The launcher was starting the writer at nice 5. It now leaves the process at normal priority and the writer reports dropped active blocks, queue overflows, maximum arrival age, deadline lateness and HID write time. A synthetic run using a local socket and stubbed HID delivered all 225 active blocks at either priority. The priority change has not been verified in gameplay. The next comparison should test delivery under load and measure the input and output spectra of matched cues before adjusting EQ. The peaks observed above ±1 also make the limiter a candidate for later testing.

The measured iOS output preserves the signed waveform but has one channel. There is no evidence that the iOS motion mix contains the same detail as a console mix. Mono cannot deliver independent spatial channels. The converter's 1.2 kHz filter and 3 kHz output are additional constraints. No separate trigger instructions were obtained. A faithful comparison with console haptics requires a reference from the corresponding native game and a source for the other channels.

### Queue recovery experiment

The initial sender read one block per loop. When a synchronous HID write took longer than the 21.33 ms period, the next read could return an expired block. The sender then emitted silence even if the next block was already waiting. Commit `6eb33f1` drains the available input before scheduling a write, including handling partial reads. It keeps the three-block queue and 65 ms expiry. No EQ, filtering, volume, metadata or game changes were made in this step.

Measurements on the same standard DualSense, using low-level test blocks with 300 nonzero blocks in 400 total:

| Test | Active sent | Active discarded | Empty writes |
| --- | ---: | ---: | ---: |
| Original writer, outside gameplay | 209 | 91 | 47 |
| Original, repeat | 211 | 89 | 47 |
| Original plus calibration read and audio thread scheduling | 209 | 91 | 47 |
| Revised writer, outside gameplay | 254 | 46 | 0 |

Here the connected controller reported input at about 67 Hz outside gameplay. Many output calls lasted 30 ms. In a separate asynchronous test, queueing writes increased worst completion delay to 180 ms, so it was not adopted. During the foreground Endfield trial the input report rate measured about 133 Hz. The output call times in that test were also substantially shorter. Measurements in different operating conditions do not isolate a single cause for that difference.

In the first gameplay comparison, 144 nonzero blocks left PlayTools and 144 nonzero reports completed in the writer, with zero stale or empty writes, max HID time 2.6 ms and max deadline miss 3.0 ms. The app recorded five capture stalls over the full session. At 1,000 blocks all 144 nonzero blocks had already been sent and no capture stall had been logged. The user reported **silence after the first ordinary vibration**. Successful HID calls alone clearly cannot establish physical playback.

### Keeping the Apple player idle

In `fac8a33`, the first effect can still start Apple's native player to arm capture. After the stream is established, each subsequent Wwise player start begins a local playback lifetime. Pre-start zero commands, player starts, parameter changes and stops for that lifetime stay off the Apple rumble transport. Engine completion registration is deferred to the corresponding Wwise stop, so the real engine remains responsible for callback delivery. A missing writer allows Apple playback to resume on the next controls. Only the matching resident player on the Endfield indexed route uses this handoff. Standalone tests check three successive local lifetimes, registration at stop, and a mid-effect return to native playback.

The user reported punchy, nearly PS5-like effects and a noticeable delay. The writer sent 742 of 745 active blocks, with three dropped and zero empty writes. In the next foreground segment, all 192 active blocks were accepted and no empty writes occurred. These are software counts. Physical playback was confirmed by the user, not measured by an actuator sensor.

### Game Mode and latency

The installed app declares Game Mode support and belongs to the games category. macOS gamepolicyd explicitly identified Endfield and recorded Game Mode on at 22:19:10, paused at 22:20:02 and disabled at 22:20:17 during the 2026-12-12 test. The last slow writes in the session coincided with leaving Game Mode. [Apple describes the change in Bluetooth sampling rate](https://support.apple.com/en-ie/105118). This does not prove a specific output latency.

`Endfield.command` now reports Game Mode transitions during launch and gameplay in the terminal and in `~/Library/Application Support/PlayTools/EndfieldPCM/game-mode.log`. Use `Endfield.command --game-mode` to query the latest recorded transition from the last two hours. The check reads the macOS game policy log and attributes it to the last identified foreground game. An unknown status means the matching records are unavailable. The log format may change. This check does not toggle Game Mode or force a wrapper. Keep the game in macOS full screen and in the foreground to keep Game Mode active. Switching to Terminal to look at the log can pause Game Mode.

In the intermediate version (`495db86`) the writer prepared waveform mode after the previous silent tail. The first active burst targeted a 30 ms setup wait. Subsequent bursts targeted 6 ms of scheduling headroom once setup has finished. The waveform filter, limiter and intensity settings are unchanged. The writer's timing statistic covers the interval from creation of the first completed block in PlayTools to the beginning of its HID write. It excludes acquisition of that block, processing before that point, Bluetooth transit and actuator response.

With the 6 ms repeat target, the live check identified Endfield and reported Game Mode on at 22:23:57. Across 18 repeat starts, the mean writer delay for the first block was 6.73 ms and the maximum was 6.89 ms. All 389 active blocks reached HID, though the writer filled an empty queue with silence ten times. The user reported better synchronization while retaining the punch.

#### Immediate dispatch

In `7d180da` the writer no longer waits for either setup timer before sending a newly arrived attack. It sends the mode command once on the first burst and prepares the controller for the next attack during silence. If a continuation misses its deadline and the queue is empty, the writer allows up to half a block (10.67 ms) for data to arrive. New data wakes it immediately. A slightly late continuation can therefore avoid an entire 21.33 ms block of inserted silence. The writer still maintains cadence for a running effect.

A local socket test with simulated HID completion injected 6.5 ms of jitter every fifth packet. All 225 active blocks were submitted with no empty writes. The average time from the first completed block to dispatch across five bursts was 0.047 ms in the simulation. This is not a physical latency measurement.

Live run starting at 22:28:13, with Game Mode confirmed at 22:28:18. The first controller segment produced 1,276 blocks, including 402 active blocks. The writer submitted all 402 active blocks. Across 17 burst starts the delay from creation of the first complete block to the start of its HID write averaged **0.052 ms** and peaked at **0.302 ms**. Four empty writes and two upstream capture gaps occurred during the segment. These counters do not verify radio delivery or physical latency. macOS paused Game Mode at 22:30:15 when leaving foreground gameplay.

Two prior game exits also produced Unity worker-thread crash reports in pthread_getspecific. The same pattern appeared in earlier builds. These are distinct from the fixed main-thread Wwise reader fault. Their cause is unconfirmed.

### PlayCover launch and timing update

The library launch on 2026-12-13 confirmed that an attached DualSense could report an unset player index. With the adapter enabled in controller mode, PlayTools now assigns Player 1 to the sole unassigned DualSense before adding its Wwise output. The log showed the transition from −1 to 0 and a successful indexed output. The user confirmed rumble returned.

The immediate writer sent the first 532 active blocks without active losses, with two empty writes. Later, after Game Mode switched off, slow writes and losses accumulated. Across the session before the writer change, 36 of 1,061 active blocks were dropped and 234 writes took longer than one block. These timings cannot isolate the cause of the perceived loss of detail.

In `85027be`, the writer targets 6 ms from creation of each burst’s first completed block, counting socket travel toward that budget. It keeps the late-continuation grace period. After a delayed write it can regain up to about 5.33 ms per report, with start times at least 16 ms apart. It does not change waveform gain, filtering, channel mapping or report payloads.

A socket test with simulated HID success delayed every fifth block by 12 ms. Both versions delivered 225 active blocks in five bursts. Immediate dispatch inserted four silent blocks. The revised writer inserted zero and averaged 6.60 ms between creation of the first complete block and dispatch. This test excludes Bluetooth and actuator latency. A sustained 30 ms output interval still cannot carry every 21.33 ms block in real time. Retest in macOS full screen with Game Mode confirmed.
