# Progress

Running log of where the port stands. Newest status first; the dated log at the bottom keeps the history.
Every behaviour change to the game is also listed, with its reason, in [CHANGELOG.md](../CHANGELOG.md).

## Status (2026-11-23)

| Phase | State | Notes |
|---|---|---|
| 1. Audit | Done | Findings below. |
| 2. Desktop proof of concept | Done | Plays on stock Godot 4.1.1 with our autoloads; first round played by touch only. |
| 2b. Manual Android test build | Done | Runs on a Galaxy S24 Ultra (Snapdragon 8 Gen 3, Android 16) with ETC2 textures and Forward+. Look matches the PC, including the dealer's face. |
| 3. Platform stubbing | Started | Steam stub, local achievements, offline leaderboard and the multiplayer lock are in. Platform/Multiplayer interfaces and MULTIPLAYER_NOTES.md still to do. |
| 4. Input | Started | Touch adapter is in. Confirm-before-shoot, bigger hit areas, back button, glyphs and haptics still to do. |
| 5. Rendering and performance | In progress | Forward+ on Android; ETC2 transcoding (PC reference); shadow optimizer (mixed), blinker fix, 16-slot shadow atlas, engine shadow-update budget, 60 Hz display request, 60 fps cap; settings render_scale, shadow_softness, shadow_resolution, idle_fps (off by default). Still to do: presets with auto-detect, shader warm-up, low/mid-range devices, on-device transcoding. |
| 6. Launcher | Not started | Will use the user's launcher UI kit and touch-controls kit (both native Java, GPL-3.0). The Android engine build it needs now works. |
| 7. Verification | Not started | |

## Decisions

| Decision | Choice | Who | Why |
|---|---|---|---|
| Launcher architecture | Native Android launcher built with the user's UI kit; the game runs in a Godot activity in its own process | User | Gives the kit's exact look, the system file picker, D-pad focus and notch handling for free. |
| Decompiler on the phone (gdsdecomp) | Not included | Claude | The game's scripts are plain text in the PCK (Godot 4.1 has no bytecode), so no decompiling is needed; gdsdecomp releases probably no longer build against 4.1.1. GDRE Tools stays a PC-only analysis aid. |
| Android renderer | Forward+ (same as the PC) on capable phones | Claude, after the user's visual reports | Compatibility loses colour adjustments and glow. Mobile looked identical on the PC, but on the Adreno 750 it drops the shadows on the dealer's face. Forward+ on the phone matches the PC frame for frame. Mobile and Compatibility stay as candidates for weaker phones. |
| `using_steam` | Left on | Claude | Keeps the Steam edition's content (bathroom CRT leaderboard machine, achievements); the stub answers offline. Turning it off made the game call itself the itch.io edition. |
| User data folder | `BuckdroidRoulette` (custom user dir) | Claude | Test builds must never read or write the PC game's real saves. |
| Idle pacing default | Off (setting `idle_fps = 30` turns it on) | User | Only helps on still screens; real play rarely stays still. |
| Optional settings | 3D resolution (`render_scale`), idle pacing and similar trade-offs are user settings, not forced defaults | User | The user wants to choose look-vs-heat trade-offs themselves. |
| Own engine build for Android | Yes, Godot 4.1.1 + patches in `engine/patches/` | User | Needed for engine fixes (shadow budget, 60 Hz) and later for on-device texture conversion. |
| **License** | **Open — needs the user** | — | The UI kit is GPL-3.0-or-later. Either the user relicenses the kit (if they own all of it) and the project is MIT, or the project is GPL-3.0. |

## Key findings

- **Game:** Buckshot Roulette v2.2.0 hotfix 6 (Steam, Windows). Engine 4.1.1-stable with GodotSteam compiled in; embedded PCK format 2, not encrypted. Version identification data is in `patches/versions.json`.
- **Scripts** are plain-text `.gd` in the PCK, so on-device patching is a text edit.
- **Steam:** the game only prints the result of `steamInit` and has a `using_steam` flag, so there is no ownership check to get around. On our engine there is no built-in `Steam` object; an autoload named `Steam` takes its place and the game's scripts compile unchanged.
- **Touch:** the game picks what's under the pointer over two frames and only acts on a click if something was already under it. Godot's built-in touch-to-mouse emulation sends the move and the press together, so every tap on a 3D object missed. Fixed by `BuckdroidTouch`.
- **Coordinates:** events reach `_input` already in the game's 960×540 base space; `Input.parse_input_event` expects window pixels. Convert with the root window's final transform before re-sending.
- **Rendering on Android (Adreno 750, Mobile renderer):** animated `GeometryInstance3D.transparency` has no effect, so faded objects (the DEALER/YOU choice text, blood) stayed visible. Fixed by `BuckdroidTransparencyFallback`. Colour and brightness otherwise match the PC: the game area's 10th/50th/90th luminance percentiles are identical (0/47/120).
- **Phone-only quality cuts:** Godot 4.1 has `.mobile` overrides that apply automatically on phones: vertex shading, Lambert diffuse, hard shadows at half resolution, cheaper glow upscaling, reduced sky reflections. The user saw this as a flat dealer face, odd colours and weak shadows. The Mobile renderer on the PC doesn't use these overrides, which is why desktop comparisons looked fine. Android builds now set them to the PC values (list them with the test driver's `mobile_settings` step).
- **The dealer room** has about 18 shadow-casting omni lights, which matters for Phase 5 performance on weaker phones.
- **Textures:** 874 S3TC textures (416 MB). Phones don't report S3TC, so Godot finds no loadable variant and scene loading fails. Needs ETC2 transcoding (dev builds use a software-decode shortcut for now).
- **Screen:** without immersive mode, Android reserves the status bar and the game draws in a smaller, offset box. Godot 4.1's Android runner turns immersive mode on with the `--use_immersive` argument.

## Where we stopped (2026-11-23)

**State:** the phone (Galaxy S24 Ultra) runs the game on our own patched Godot 4.1.1 Android engine (patches 0001 diagnostic, 0002 shadow-update budget, 0003/0004 60 Hz display, 0005 flicker fix). The look matches the PC. Gameplay works start to finish (user playtests). Everything is committed (latest: see `git log`).

**Heat, real play (unplugged, ~15-20 min, temperature read right after):**

| Session | Build | Skin after | Throttling | Shadow draws / frame | GPU ms / frame (capped) |
|---|---|---|---|---|---|
| 1 (morning) | official engine, mixed + blinker + atlas fixes | 38.9 °C | status 1 | ~2,000 | 17.6 |
| 2 | + our engine with shadow budget | 39.4 °C | status 1 | ~1,420 | 16.2 |
| 3 | + 60 Hz display (was 120 Hz) | 38.1 °C (only 8.4 min, started at 35.8 °C) | status 1 | ~1,370 | 14.8 (avg 58.8 fps; under 55 fps 13% of the time, from 56% / 38%) |

The waste is removed; at 60 fps the GPU still needs ~16 of 16.7 ms in real play, so savings went into smoother frames (time under 55 fps 56% → 38%) rather than lower temperature. The 120 Hz panel (found via the user's refresh-rate overlay) is the remaining no-look-change saving; session 3 measures it. If still too warm, the trade-off options (user's choice): key lights' shadow budget, cheaper shadow method for the backroom light, `render_scale` below 1, a 45 fps cap.

**Done today:** in-game telemetry logger (`telemetry = on`, CSV in the app's telemetry folder; Android doesn't let the app read temperatures, so temperatures come from `adb` while plugged in); Android SDK/NDK/JDK 17 setup and engine build; shadow-update budget (−11 to −16% GPU on the phone); 60 Hz display request (renderFrameRate 120 → 60); flicker on fading objects fixed (transparency fallback only for the Mobile/Compatibility renderers; Forward+ fades correctly); settings `render_scale`, `transparency_fallback`; idle pacing off by default.

**How the phone sessions work:** the user plays unplugged and plugs back in right after; `.work/heatplay.sh` (background, read-only) logs live temperatures from `dumpsys thermalservice` ("Current temperatures from HAL" section) every 30 s; pull `/sdcard/Android/data/com.godot.game/files/telemetry/` afterwards. Always `adb -s R5CY54G6DWF`. "Stay awake" is on (the user enabled it). The user allows launching/stopping the test app via adb, never taps.

**Flicker on fading objects: FIXED (engine patch 0005, 2026-11-23 evening).** Symptom: every transparent object (health display symbols and DEALER/name labels, ejected shells, saw-cut barrel tip, fading items) vanished for single frames, most visibly while the shell tray turns at round start. Findings: the game never hides them (test-driver `watchall`); the renderer's object/draw counts and the transparent list are identical on vanish frames, nothing is skipped (`watchrender`, temporary engine log), and unshaded copies still vanish, so it was the GPU reading wrong data for the whole transparent pass. Repro without the user: test-driver step `flipdemo 20` (camera on the health display, tray turned 20 times) plus `adb screenrecord`, counted frame by frame (`.work/flipcap.sh`): 4-28 vanishes per run. Trigger: frames mixing cube-shadow and paraboloid-shadow redraws (all-cube or all-paraboloid: 0; shadow budget interval 1: 0), which the budget makes frequent but also happens on its own in play. Cause: Godot 4.1 Forward+ reuses scene-data uniform buffer slot 0 for the shadow passes, the opaque pass and the transparent pass (rewritten between opaque and transparent) within one frame. Fix: the transparent pass uses slot 1 and shadow passes slots 2+. After: 0 vanishes in 3 runs (60 tray turns each), image identical. A render-pass dependency fix was tried first and did not help. Note: `.work/apk_ours.sh` now verifies that the signed APK really carries the new engine (a silent signing failure once left the old APK installed).

**Next steps:**
1. Heat: done for now (session 5: steady 60 fps, no throttling, GPU 12.9 ms). Optional further no-look savings: the six small LS lights (up to ~15% of the remaining load), the table light. If more is needed later, test the game on a newer Godot (user decision: shadows first, then newer engine). Heat-adaptive render scale (ADPF thermal headroom) remains an idea.
2. Phase 4 controls: confirm-before-shoot, hit areas, back button, controller glyphs, haptics, and the on-screen controller from the user's touch-controls kit.
3. Phase 6 launcher with the user's UI kit (needs the license decision: MIT vs GPL-3.0).
4. On-device texture conversion (needs the etcpak compressor enabled in our engine build).
5. Presets with auto-detect for weaker phones; test on low/mid-range devices.

### Previous end-of-day notes (2026-11-22)

**Heat and performance, Galaxy S24 Ultra, 15 min idle at the table, no idle pacing (unattended runs, `.work/heatab*.sh`):**

| Run | Build | Skin max | Processor max | Throttling |
|---|---|---|---|---|
| A | Forward+, mixed shadows | 42.1 °C | 49.1 °C | status 2 after 13 min |
| B | A + idle pacing (best case, still screen) | 36.0 °C | 38.9 °C | none |
| C | A + blinker fix | 39.1 °C | 46.8 °C | none |
| D | C + 16-slot shadow atlas | 39.0 °C | 45.5 °C | none |

GPU per frame at the idle table, uncapped: original 26.2 ms → mixed 13.1 → blinker fix ~9.7 → atlas layout ~9.7 in a run where the default layout measured 11.6 (run-to-run spread is about 1-2 ms). Shadow draw calls per frame: 2,451 → 1,396 → 1,197 (0 on a still frame). The look matches the PC (frame-by-frame checks).

**Findings that matter for next time:**
- Godot 4.1 does cache positional shadows, but two things defeated it here: the 32 blinking table indicators (material swaps) and too few full-size shadow atlas slots. Both fixed in `src/render/render_settings.gd`.
- What still redraws: the fill lights that reach the dealer, because his animation really moves him (a second animation besides the head bob). Pausing the head bob alone changes nothing.
- At a 60 fps cap, extra GPU savings now show up only weakly in temperature: the rest is screen, CPU, and USB charging during tests. A real-play session (not idle) with all fixes hasn't been measured yet.
- The idle-pacing feature only helps on still screens; the user pointed out real play rarely stays still for 2 s. It stays on (free), but it isn't the heat fix.
- Measurement rules: compare GPU costs uncapped (`fpscap 0`); with the cap the phone lowers its GPU clock. Read live temperatures from "Current temperatures from HAL" in `dumpsys thermalservice`, not "Cached temperatures". Use `adb -s R5CY54G6DWF` (an emulator from another project is often attached). The user allowed launching/stopping the test app over adb; never send taps. "Stay awake" is on (the user turned it on).

**Engine:** Godot 4.1.1 source in `engine/godot/` (gitignored), Windows runtime builds with `engineuild_windows.bat` (about 11 min clean, 1 min incremental). Patches: `0001` diagnostic (`BUCKDROID_SHADOW_DEBUG=1`), `0002` shadow-update budget. **Android engine build works (2026-11-23):** JDK 17, SDK 33, Build-Tools 33.0.2, NDK r23c, CMake in `.cache/` (`enginendroid_sdk_setup.bat`; the user accepted the Android SDK License only — other license acceptances that sdkmanager added were removed), `engineuild_android.bat debug` produces `engine/godot/bin/android_debug.apk`. The test app on the phone now runs our engine (`custom_build`).

**Real-play session 2026-11-23 (official engine, before the budget):** unplugged, 21 min: 38.9 °C skin, throttling status 1, 50 fps average, 2,000-2,700 shadow draws per frame (moving items/hands/dealer), GPU about 18 ms per frame (capped, so clock-scaled). In-game telemetry logger (`telemetry = on`) works; Android doesn't let the app read temperatures (needs the launcher's Java code later). Budget measured on our engine: about 11-16% less GPU.

**Real-play session 2 (our engine + budget, unplugged, 15 min in the dealer room):** shadow draws per frame about 2,000 → 1,420 (−29%), GPU 17.6 → 16.2 ms (−8%), time under 55 fps 56% → 38%, average fps 50.2 → 51.8; temperature right after 39.4 °C skin, throttling status 1 (morning: 38.9 °C, status 1, 17 min). Conclusion: the waste is gone; at 60 fps the GPU still needs about 16 of 16.7 ms per frame in real play, so savings show up as smoother frames, not lower temperature. Then (same day): the panel was found running at 120 Hz while the game draws 60 fps; engine patch 0003 requests 60 Hz (confirmed renderFrameRate 60). The flicker on fading objects came from the transparency fallback, which is now off on Forward+. New settings: render_scale; idle pacing off by default (user decision). Real-play heat with the 60 Hz fix not measured yet. Remaining trade-offs if still needed: key lights' shadow budget, a cheaper shadow method for the large backroom light, a 3D render scale below 100%, or a lower frame rate in calm scenes.

**New from the user:** `touch-controls-kit.zip` (on-screen controller, GPL-3.0, gitignored) is to be used for an on-screen controller in the launcher phase, next to the launcher UI kit.

**Next steps (suggested order):**
1. A real-play heat session with all fixes (the user plays; temperatures recorded in the background).
2. If still too warm: measure CPU time per thread, try a lower screen-resolution scale option, and test without USB charging for a fair number.
3. Android engine build setup (SDK/NDK/JDK 17) — needed for the launcher and on-device texture conversion.
4. Phase 4 controls (confirm-before-shoot, hit areas, back button, controller glyphs, haptics) and the on-screen controller from the user's kit.
5. Phase 6 launcher with the user's UI kit; license decision (MIT vs GPL-3.0) is still open with the user.

### Earlier notes on the face investigation (first session)
What was known then:
- The colour problem is solved: it came from the dev-only S3TC software decoding. With ETC2 the frames' average colour matches the PC within about 1%.
- Shadows: a same-frame experiment on the phone showed the 16-bit positional shadow atlas loses most shadows on the Adreno 750, and 32-bit brings them back. Setting `positional_shadow/atlas_16_bits = false` as a project setting did **not** change the result (the table frame stayed at the 16-bit brightness). So a runtime override was added, `src/render/render_settings.gd` (autoload `BuckdroidRender`), which sets the root viewport to 32-bit on Android and logs `[buckdroid] shadow atlas ... 16-bit=...`. **It is built into the code but not yet tested on the phone.**
- Frame comparisons must use moments that always play the same way. Shell order is random, so "after the shot" differs between runs (one run's player shot themselves). Use the intro right after signing the waiver: `.work/td.txt` takes dealer shots 14–23 s after Enter. Capture the PC reference with the same script, using Forward+ without `--rendering-method`.

**Next steps for this issue:**
1. Rebuild the Android PCK (`--android --dev --etc2-dir .work/etc2`). Push it plus `.work/td.txt` as `tp.txt`, have the user open the app, then pull `shots/`. Check logcat for `16-bit=false`, and compare the `q2..q5` dealer frames with the PC run.
2. If the face still differs: try other shadow settings at runtime (soft shadow quality, shadow bias/normal bias on the dealer's lights, atlas quadrant subdivisions). Also check the per-object light limit of the Mobile renderer (8 omni lights per mesh; the dealer room has about 18 shadowed omnis). It looked identical on the desktop Mobile renderer, but driver-side culling may differ. Check fragment precision on Adreno too.
3. Last resort: compare against the Forward+ renderer on the phone (`rendering_method.mobile = forward_plus`) to see whether the Mobile renderer itself is the cause.

(Outcome: steps 1–2 confirmed the 32-bit atlas works but wasn't enough; step 3, Forward+, was the answer.)

**State of the phone:** the test app `com.godot.game` is installed with a 739 MB test PCK in its app storage (`/sdcard/Android/data/com.godot.game/files/`). The APK runs whatever script is in `tp.txt` when opened; it's currently empty, so the game plays normally. To remove everything: uninstall the app, which also deletes its files.

## Open items (next steps, in order)

1. Finish the dealer-face investigation (above).
2. On-device ETC2 transcoding (the PC reference `tools/transcode_etc2.gd` is done and converts all 874 textures in 49 s). Needs the etcpak compressor in our own engine build (the official export templates don't include it). Measure time and memory on low/mid phones.
3. Phase 3 interfaces: `Platform` and `Multiplayer` autoload contracts; write `docs/MULTIPLAYER_NOTES.md`.
4. Phase 4: confirm-before-shoot on touch, bigger hit areas (waiver keypad), Android back button, controller glyphs, haptics.
5. Phase 5: Low/Medium/High presets (Compatibility as Low), render scale, FPS cap, shader warm-up, profiling on low/mid devices.
6. Phase 6: launcher with the UI kit (after the license decision).
7. Test devices: low-end and mid-range phones are still needed for the performance targets.

## How to test (developer machine only)

```text
python tools/build_patched_pck.py "<Steam folder>/Buckshot Roulette.exe" .work/patched.pck --dev
Godot_v4.1.1-stable_win64_console.exe --main-pack .work/patched.pck -- --bd-script=<script> --bd-out=<folder>
```
Android test build: `--android --dev --dev-s3tc-fallback`, then `tools/make_test_apk.py` on the official 4.1.1 template, sign with a local debug key, and push the PCK to `/sdcard/Android/data/com.godot.game/files/game.pck`. Test-script steps are documented at the top of `src_dev/test_driver.gd`.

Rules learned the hard way:
- Don't drive a real phone with blind `adb input tap`. Taps go to whatever app is in front; one hit the game's Discord button. Use the in-game test driver, and check the focused app before any screenshot.
- In Git Bash, set `MSYS_NO_PATHCONV=1` for adb and phone paths, but give Python Windows-style paths.

## Log

- **2026-11-23** Real-play sessions with the in-game telemetry logger. Android SDK/NDK/JDK setup (only the Android SDK License accepted) and our own Android engine build. Engine patches 0002 (shadow-update budget) and 0003 (60 Hz display request). Fixed the fade flicker (fallback off on Forward+). New settings render_scale, transparency_fallback; idle pacing off by default (user). Noted the user's touch-controls kit for the launcher phase.

- **2026-11-22 (second session)** Deterministic frame comparison showed the 32-bit atlas works but the dealer's face still lacked shadows on the Mobile renderer; Forward+ on the phone matches the PC, so Android switched to Forward+. Profiled on the phone: shadows were the whole cost (37 fps → 120 fps without them). Built the shadow optimizer (skip unlit lights, paraboloid fill lights): 60–71 fps with the face intact. 60 fps cap.
- **2026-11-22 (later)** Phone visuals: found Godot's phone-only quality cuts (vertex shading etc.) and set them to the PC values. Found that the S3TC software decoding washed out colours, and wrote the ETC2 transcoder; colours now match. Found the 16-bit shadow atlas losing shadows on Adreno, and added a runtime 32-bit override (untested). Test driver gained `inspect`, `lights`, `mobile_settings`, `texinfo`, `setall`, `vp`. Rule: compare only deterministic frames.
- **2026-11-22** Phase 1 audit. Repo set up with a strict `.gitignore`. PC tools (`gdpck.py`, `ecfg.py`, `build_patched_pck.py`). Steam stub, platform, boot (multiplayer lock), touch adapter, dev test driver. Desktop: full intro, waiver and first round by touch; controller menu navigation works. Android: official 4.1.1 template plus `_cl_` main-pack test APK; runs on S24 Ultra; switched to Mobile renderer; transparency fallback; immersive mode.


**Heat session 4 (2026-11-23 evening, flicker fix + 60 Hz, unplugged 17 min from 33.6 °C):** skin 39.4 °C, AP 42.5 °C, throttling status 1; fps 56.1 avg (58.3 → 53.8 as the phone heated), GPU 16.3 ms of 16.7, under 55 fps 38%, ~1,360 shadow draws/frame. Same as sessions 1-3: the GPU is maxed at 60 fps.

**GPU cost breakdown at the table (dealer idle, 2026-11-23):** at a locked 60 fps the GPU clock drops when work drops, so GPU ms reads flat; measure GPU clock x busy instead (`.work/gpusample.sh`, read-only sysfs `kgsl-3d0/devfreq/cur_freq` and `gpu_busy_percentage`, windows marked by `log win_start/win_end` in `.work/tcost.txt`). Load (MHz x busy): base ~535 (661 MHz, 81%); all shadows off 278 (-48%, 366 MHz); render scale 0.75 457 (-14%); 0.85 483 (-10%); hard shadows (soft quality 0) 476 (-11%); 2D screen overlays off ~-1%; glow is off in this scene. Power rises faster than clock (voltage), so shadows are roughly half or more of GPU power. vsync off does not unlock the frame rate on this phone. New test-driver steps: `vsync`, `nodeprocess`.

**Per-light shadow cost (GPU load, each light's shadow off alone):** backroom main (cube, range 44.6) -20%; tabletop interior (cube) -4%; each of the six small LS lights (paraboloid) 0-4%; door3 and the two lights without shadows ~0. Fix: patch 0006 cube-light budget, interval 3 on Android (-13% at the table). Next: real-play heat session 5 with patch 0006; if not enough, test the game on a newer Godot (user decision: shadows first, then newer engine).

**Heat session 5 (2026-11-23 evening, + patch 0006 big-light shadow refresh every 3rd frame, unplugged ~17 min from 32.8 °C):** skin 38.9 °C, AP 44.1 °C, **throttling status 0** (session 4: 39.4 °C, status 1). fps 60.0 avg, steady to the end (thirds 60.2 / 60.2 / 59.5; session 4: 58.2 / 56.6 / 53.3); time under 55 fps 1% (39%); GPU 12.9 ms per frame (16.5), flat across the session (session 4 rose 14.8 → 18.3 as the phone throttled); shadow draws/frame 772 (1,393). The user: "feels much better", look unchanged. Skin temperature is about the same because the phone now holds full speed instead of throttling.

**More cooling tests (2026-11-23 night, with patch 0006):** the game renders its 3D at only 960x540 (stretch mode viewport), so the cost is not pixels: the shadow passes draw ~860k triangles per frame versus ~72k visible. Measured (GPU load, clock x busy): shadow atlas 2048 -4%; mesh LOD threshold 4 -4% (visibly changes thin cables); atlas 2048 + LOD 2 together about -3%. Frozen-scene screenshots show no visible change for atlas 2048 / LOD 2, but the gain is too small for a default change: both stay user options (graphics.ini `shadow_resolution`, new `mesh_detail`; `shadow_softness` now documented in the file). Defaults stay original.

**Newer engine test (Godot 4.6.3, started 2026-11-23 night, user decision):** official 4.6.3 (checksum-verified, in `.cache/godot-4.6.3`). Two data adaptations make the game load (`build_patched_pck.py --dev-newer-engine`): the global class list needs `is_abstract`/`is_tool` per entry (else every class_name type is unknown and the menu is black), and the multiplayer-only `MP_ItemResource_User.gd` has four Node-typed `@export`s in a Resource script, which 4.2+ rejects (the `@export` is dropped). Old mesh surfaces are upgraded at every load (warning only). PC intro run vs 4.1.1, differences: the dealer's head sits lower; a dark box over the player's half of the table; the smoking man in the corridor is invisible (user report; cigarette visible). Likely skeleton/skinning and a material/lighting change. Next: measure GPU load on the phone with the official 4.6.3 Android template before fixing anything.

**Newer engine result (2026-11-23 night):** official 4.6 Android templates are built with `disable_path_overrides` and refuse `--main-pack` from the app folder ("Unable to setup the Godot engine"), so we build our own (`engine/build_android46.bat`, source in `engine/godot46`, needs NDK 29.0.14206865, platforms;android-36, build-tools;36.1.0). The 4.6 launcher activity is `GodotAppLauncher` (test scripts now resolve it). Same table scene, same content, no shadow budgets on either: **4.1.1 load ~580 (713-741 MHz), 4.6.3 load ~490 (629-635 MHz): -16% GPU**; CPU main loop 17 ms → 14 ms; worst frame 19 → 17 ms. Our 4.1 with patches 0002+0006 is ~465. Estimated 4.6 + ported budgets: ~390 (-15% vs today). Costs: the three visual differences (dealer head lower, dark box on the player's half, invisible smoker), repeated "BUG, indexing did not unpair geometries from light" errors, porting patches 0002/0003/0004/0006 (0005 may be obsolete; must re-check the flicker). The phone is back on the current 4.1 build.

**Where we stopped (2026-11-23, late night): moving to Godot 4.6.3 (user decision), visual fixes in progress (PC only).** Causes found for the three 4.6 differences:
1. *Smoker invisible / dealer head lower:* `MeshInstance3D.skeleton` defaulted to `".."` in 4.1, so the game's scenes don't store it; 4.6 defaults to empty, so skinned meshes under their Skeleton3D lose their skeleton and draw unanimated in bind pose (test-driver `skintest` showed `skeleton=` empty on 4.6). Node transforms and skeleton poses are identical on both engines (`geodump` diff), mesh arrays and skins too.
2. *Dark box over the player's briefcase hatch:* fixed by rebuilding the hatch's mesh from its arrays (`remesh`); the rebuild drops the separate shadow mesh, so the suspect is 4.6's on-load upgrade of the 4.1 shadow mesh (self-shadowing). Not proven yet which part.
New autoload `src/compat/newer_engine.gd` (BuckdroidCompat, inactive on 4.1): sets empty skeleton paths under a Skeleton3D back to "..", rebuilds shadow meshes from their arrays. First test run of it was in progress at the stop; check `.work/cf46_cmp.png` (4.1 vs 4.6+compat at corridor/table/dealer). Remaining plan: confirm fixes (else rebuild whole meshes, measured 369 ms for 582 meshes on PC), port engine patches 0002/0006 (shadow budgets), 0003/0004 (60 Hz, Java side changed in 4.6), re-test the flicker (0005), switch versions/build tools to the 4.6 target, phone GPU measurement and a full user playthrough. 4.6 build: `engine/build_android46.bat` (source `engine/godot46`, NDK 29); 4.6 launcher activity is GodotAppLauncher. The phone still runs the working 4.1 build.

Note: the first BuckdroidCompat test run stopped after the menu screenshot (no script errors logged, only q0_menu.png). Next session: check whether the compat autoload stalls the intro on 4.6 (log in .work/cf46.log), then fix and rerun.

## Moved to Godot 4.6.3 (2026-11-24, user decision; Claude's choices while the user was away are marked *choice*)

**State:** the phone runs our own Godot 4.6.3 build (`engine/godot46`, `engine/build_android46.bat`, patches in `engine/patches46/`) with 4.6-target data (`build_patched_pck.py` now defaults to `--target-engine 4.6`; `--target-engine 4.1` keeps the old path with `engine/godot` and `engine/patches/`). Scripted check on the phone: intro, bathroom, waiver, first round (grab gun, DEALER/YOU choice, shot, shell ejects, dealer's turn) all work; no script errors.

**4.6 compatibility (`src/compat/newer_engine.gd`, autoload BuckdroidCompat, does nothing on 4.1):**
1. Skeleton path default: 4.1 defaulted `MeshInstance3D.skeleton` to "..", 4.6 to empty; skinned meshes under a Skeleton3D get ".." back. Fixes the invisible corridor smoker and the dealer's head pose (verified against 4.1 screenshots).
2. Broken shadow meshes from 4.6's on-load upgrade of 4.1 mesh data (dark box over the player's briefcase hatch): each mesh with a shadow mesh is replaced by a fresh copy built from its own arrays (*choice*: at runtime, ~218 ms for 535 meshes on the PC, once per scene; could move into the conversion step later). Changing `shadow_mesh` in place crashes 4.6 (segfault), so the whole mesh is replaced.
3. Data adaptations in the PCK builder: global class list fields (`is_abstract`, `is_tool`), four Node-typed `@export`s in the multiplayer-only `MP_ItemResource_User.gd` relaxed.

**Engine patches on 4.6:** 46-0001 shadow-update budget (paraboloid + cube intervals, same settings as before); 46-0002 60 Hz request (VkSurfaceView); 46-0003 touch-boost opt-out moved into GodotActivity (the 4.6 view only has the application context). *choice*: the flicker fix (4.1 patch 0005) is NOT ported: 4.6 showed 0 vanishes in 2 scripted 20-flip runs (4.1 had 4-28 per run). Patch 0001 (diagnostic) not ported.

**Measured on the phone, same session (GPU load = clock x busy at the table):** 4.1 + budgets 480; 4.6 without budgets 495; **4.6 + budgets 458 (-5% GPU vs 4.1)**; CPU main loop ~18 → ~15 ms (-18%); worst frame 19-20 → 17 ms. The budgets and 4.6's own light culling overlap, so the GPU gain is smaller than the first estimate (-15%). Real-play heat on 4.6 not measured yet (needs the user).

**Known:** repeated engine errors "BUG, indexing did not unpair geometries from light" and "geom->softshadow_count==0 - BUG!" (also on the unmodified official 4.6 build; no visible effect yet). Old mesh surfaces are upgraded at every load (warning spam; load time). 4.6 launcher activity is GodotAppLauncher.

**Next:** real-play heat session on 4.6 with the user, user playthrough check (menus, all items, endings, endless mode), then Phase 4 controls.

**Heat session 6 (2026-11-24, Godot 4.6.3, short: 6 min of play from 34.2 °C):** skin 36.5 °C, AP 39.0, status 0. fps 60.2, under 55 fps 1%, GPU 12.7 ms (session 5 on 4.1: 12.9), shadow draws/frame 423 (772), median worst frame 20.4 ms (22.1), logger cpu_ms 18.4 (28.4; includes waiting, indicative only). Too short for a temperature comparison; a full 15-20 min session from ~33 °C is still needed.

## Optimization round on 4.6 (2026-11-24, user away; *choice* = decided by Claude)

Research (Godot docs, Android ADPF guide, Arm/Qualcomm notes, earlier Arm Godot posts): on phones the Mobile renderer is the efficient path (no clustered lighting, subpasses, FP16 since 4.5); frame pacing via Swappy is strongly recommended by Godot's own build ("without Swappy ... there will be stutter"); thermal headroom (ADPF) should drive gentle quality steps before throttling; resolution is the main heat lever, then shadows.

Done:
- *choice* **Swappy frame pacing compiled in** (`swappy=yes`, Godot's `misc/scripts/install_swappy_android.py`, official godot-swappy release). Our earlier 4.6 builds had none. Default mode `display/window/frame_pacing/android/swappy_mode` = 2 (auto).
- *choice* **Heat guard** `src/render/thermal_guard.gd` (autoload BuckdroidThermal, graphics.ini `thermal_guard`, default on): reads `PowerManager.getThermalHeadroom(10)` and `getCurrentThermalStatus()` every 10 s through Godot's built-in AndroidRuntime plugin (no engine change); at headroom >= 0.95 lowers the 3D scale by 0.1 (min 0.7), restores after 60 s below 0.80. Headroom/status/3D scale now in telemetry (`thermal_headroom,thermal_status,scale_3d`) and in the fps overlay ("heat 0.62"). First reliable heat signal from inside the app. Untested on the phone yet.
- CPU profiling on the PC (test-driver `perfmon`, `procscan`, `animscan`, `treescan`): per-frame process time ~5 ms on the desktop CPU, but no script or scene part stands out (all < 0.1-0.5 ms, noise ±0.3 ms); our autoloads are negligible; animations ~0.4 ms. *choice*: not chasing it further.
- Mobile renderer on 4.6 (PC): with `transparency_fallback` on (auto does this for non-Forward+ renderers) the in-game image matches Forward+ (mean difference ~1 level); fades pop instead of fading. The 4.1-era Adreno face-shadow loss must be re-checked on the phone. *choice*: candidate for an optional "cool" renderer setting, not the default.
- `.work/abtest.sh` (needs the phone): installs the Swappy build, then base / Mobile renderer / separate render thread (`rendering/driver/threads/thread_model=2`) / both / base again, each with a frozen dealer close-up (face-shadow check) and GPU clock x busy plus the game's CPU time (now sampled from /proc/<pid>/stat by `.work/gpusample.sh`).

Next when the phone is back: run `bash .work/abtest.sh` (~25 min, unattended), check thermal guard log lines and telemetry columns, then a full heat session.

**A/B on the phone (2026-11-24, Godot 4.6.3 + Swappy, GPU load = clock x busy at the table, CPU = % of one core):**

| Variant | GPU clock | GPU load | CPU | fps / worst frame |
|---|---|---|---|---|
| Forward+ (base) | 578-590 MHz | 454-462 | 67-69% | 60 / 23-33 ms |
| **Mobile renderer** | **366 MHz** | **273-278 (-40%)** | 68% | 60 / 29-34 ms |
| Forward+ + separate render thread | 590-602 MHz | 449-461 | 79% | 58-59 / 34-35 ms |
| Mobile + separate render thread | 366 MHz | 266 | 79-82% | 58-59 / 33-35 ms |

Frozen dealer close-ups: Mobile matches Forward+ (mean difference 1.2; face shadows intact, so the 4.1-era Adreno shadow loss is gone in 4.6). The heat guard reads the headroom (overlay showed "heat 0.7x, status 0"). *choice*: separate render thread rejected (more CPU, fps dips).

**Mobile renderer is now the Android default** (*choice*; `patches/versions.json` rendering_method(.mobile) = mobile; `--dev-renderer forward_plus` builds the old path). Engine patch **46-0004** ports the per-instance fade (GeometryInstance3D.transparency, distance fade) from Forward+ to Mobile (fade value in instance flag bits 24-31, faded instances in the transparent pass, shader alpha starts at the fade). Verified on the phone with the script fallback OFF: DEALER/YOU labels appear only on grabbing the gun, no stray blood/labels; flicker repro 0 vanishes. `transparency_fallback = auto` now only applies to the Compatibility renderer.

**Higher frame rates:** fps_cap 90/120 (with a 90/120 Hz display request) still ran at exactly 60: Godot sets Swappy's swap interval to max(display refresh period at swapchain creation, 1/max_fps), so a cap can only lower the rate. Needs an engine change (swap interval from the requested refresh rate) plus switching the panel rate from settings. At 60 fps on Mobile the GPU sits at its lowest clock (366 MHz, ~75% busy), so 90-120 fps is possible but costs heat.

**Heat session 7 (2026-11-24, Godot 4.6.3 + Mobile renderer + Swappy, unplugged 20 min, system display setting now adaptive 120 Hz; the game requests 60 Hz and the panel went 120 → 60 when the game started):** skin **35.1 °C**, AP **36.8 °C**, battery 34.5 °C, throttling status 0. Android thermal headroom (logged every 5 s): start 0.61, quarters 0.66 / 0.70 / 0.71 / 0.71, max 0.73 (1.0 = throttling); the heat guard never had to act (3D scale stayed 1.00). fps 60.4 avg, 0% under 55, GPU 11.5 ms. Median worst frame per 5 s window 25.6 ms (Forward+ sessions: 20-22 ms) - worth a look. Comparison: session 5 (4.1 Forward+, display forced to 60 Hz, 17 min) ended at skin 38.9 °C / AP 44.1 °C. User: "temps seem MUCH better". The user thinks the 120 Hz hold did not work during play (not verified; adb cannot log while unplugged).

**Shadow lag and black flash on hovered items (user report, 2026-11-24):** caused by our shadow-update budget (redraw every 3rd frame) on 4.6: moving shadows lagged visibly and lifted items shadowed themselves for a moment when dropping back. *choice*: default back to every frame (`buckdroid_*_update_interval` = 1 in versions.json); `shadow_refresh` (graphics.ini) now sets both intervals for users who want it cooler. Cost on Mobile: GPU load 276 → 315 (+14%), still ~30% below Forward+. User confirmed both issues gone.

**Display stays at 120 Hz during play (user's overlay app; confirmed by a 3-min adb log: 75/75 samples at 120 Hz with the game in front)** although our VkSurfaceView requests 60 Hz. Suspect: Swappy votes the frame rate from the refresh period it read at swapchain creation (120 Hz) and overrides our request.

**120 Hz during play, cause found (2026-11-24):** SurfaceFlinger showed the game window itself requesting "120 Hz Exact" while our surface requested 60. That vote came from Swappy's display helper (it receives the activity at init and prefers 120 Hz showing each frame twice). With Swappy off (`display/window/frame_pacing/android/enable_frame_pacing` = false) the window vote is gone. *choice*: **Swappy off by default** (it also gave no better worst-frame times in session 7); still compiled in. An engine attempt that kept the window from Swappy did not help and was reverted. Remaining: bursts of 120 Hz while touching (1.5-min plugged logs: 20 of 37 samples at 60 Hz, then 25 of 37 after the next change). The touch-boost opt-out runs (also re-applied on window focus now, patch 46-0005) but likely doesn't cover Android 15+ view-based refresh voting, which applies because the 4.6 template targets SDK 36 (4.1: 33). Follow-up options: target SDK 34 in our template, or mark the game's views as not needing a high rate. User: low priority (session 7 stayed cool regardless).

**Grey screen while loading (user report):** since Godot 4.4 `change_scene_to_file` removes the old scene before the new one is in, so frames show the game's default clear colour (dark grey). Fix in `src/compat/newer_engine.gd`: black clear colour while no scene is in, game colour restored after. Verified by screen recording: the ~6 s grey gap is now black.

## Phase 4 controls (started 2026-11-24)

Recon: the game has full controller support of its own (ControllerManager, 3D selection brackets, MouseRaycast override); every click ends in InteractionManager.MainInteractionEvent() on the hovered InteractionBranch; shooting = interacting with the "text dealer"/"text you" labels; the game's exit is "hold exit game for 2 s" (back to menu).
- **Back button** (`src/input/back_button.gd`, autoload BuckdroidBack; Android's instant close off via `application/config/quit_on_go_back = false`): in the menu, back twice within 2.5 s quits; elsewhere back twice leaves to the menu by holding the game's own "exit game" action for the player. Hint via `src/ui/toast.gd` (BuckdroidToast). Verified on the phone by the user (game to menu, menu to quit, a single press only shows the hint).
- **Tap assist** (touch_adapter, controls.ini `tap_assist`, default **off**, user decision): a direct-mode tap that hits nothing goes to the nearest usable object within 10/20/32 base px (same raycast as the game). PC A/B: the same tap beside the shotgun grabs it with assist on, nothing with assist off.
- Removed on user request: confirm-before-shoot ("useless"), vibration (would add the VIBRATE permission to the app; engine commit reverted, module deleted).

## Phase 6 launcher (started 2026-11-24, license GPL-3.0-or-later by user decision)

Design (Claude's choices): one APK = our Godot 4.6.3 template + a Java launcher from the user's UI kit as the launcher activity; the game runs as the Godot activity in its own process. On-device conversion runs inside our engine: the launcher starts it with `converter.pck` (our code only) as the main pack.
- `converter/` (GDScript): `pck.gd` (port of gdpck.py), `ecfg.gd` (port of ecfg.py), `textures.gd` (from transcode_etc2.gd, pure per-texture function), `converter.gd` (identify by project.binary md5, exe size + SHA-256 check, autoload injection, overrides, 4.6 adaptations, ETC2 on WorkerThreadPool in batches, streamed pack writing, progress UI in the kit colours, status JSON for the launcher). `patches/autoloads.json` is now the shared autoload list.
- `tools/build_converter_pck.py` builds `converter.pck` (minimal project.binary, main scene, converter scripts, payload = src/ + versions.json + autoloads.json).
- Engine patch 46-0006 enables etcpak compression in export templates.
- PC test (Godot 4.6.3 editor binary): full conversion in 13 s; output identical to `build_patched_pck.py --android` except the 874 texture files (newer etcpak build), same paths and project.binary order.
- Launcher (`launcher/java/com/buckdroid/roulette/`): KitActivity + Ini from the user's kit (Ini reads empty values as the default), LauncherActivity with Game (status, pick the .exe via the system file picker, copy, convert, Play), Graphics (picture, performance, advanced: every graphics.ini key), Controls (every controls.ini key), About (ownership, not affiliated, Steam link, license). The launcher follows the phone's rotation; the game stays landscape.
- App: `com.buckdroid.roulette` ("Buckdroid Roulette"), built with `engine/build_android46.bat` then `python tools/package_apk.py <out.apk>` (adds assets/_cl_ and assets/converter.pck, aligns, signs with the local debug key).
- 2026-11-24: installed on the user's phone; the user's old settings were carried over into the new app's config (complete files from the current defaults with their values); the old test app com.godot.game was uninstalled on the user's request. NOTE: the dev test scripts in .work (costrun, flipcap, apk_ours) still target com.godot.game and the old _cl_ with the test driver; they need updating before the next scripted phone test.
- 2026-11-24, conversion moved into the launcher (user request: no separate engine window, progress in place of Play). `Converter.java` is a Java port of `converter/converter.gd` running on a background thread in the launcher process: it reads the picked .exe in place through the file picker's descriptor (no 800 MB copy), checks it, injects `assets/payload/` (src/, versions.json, autoloads.json), and converts textures with `native/bdconvert.cpp` (`libbdconvert.so`: bcdec + etcpak from Godot's thirdparty, JNI) on a thread pool. The Game card shows phase, a blue progress bar and details instead of Play, refreshes 4x a second, survives rotation, keeps the screen on. Native output vs Godot's: 150/874 byte-identical, the rest differ by float rounding; PSNR 37.38 dB vs Godot's 37.29 dB. Engine patch 46-0009 adds `launcher/jniLibs` to the app; `native/build_android.bat` builds the library (gitignored). `converter.pck` is no longer shipped (the GDScript converter stays as the PC reference). Needs about 1.2 GB free while converting.
- Normal-map fix (commit 0f3e48a): conversions made before it have wrong normal maps (green channel stuck); set up again from the .exe once.
- 2026-11-24, on-screen buttons from the user's touch-controls kit (GPL-3.0, same as ours): `TouchPad` (adapted TouchControlsView) is added over the game by GodotApp (engine patch 46-0010) and presses joypad buttons on a virtual Godot pad (slot 15) through `GodotLib.joybutton` on the render thread. Layout for this game's controller support: D-pad, A (use), B (back), MENU (Android back = BuckdroidBack). Touches that start off a button go to the game as normal taps. `TouchRenderer` and `TouchLayoutEditorActivity` copied from the kit (editor opened from Controls -> On-screen buttons). Tested by the user: works. On the user's request the buttons are now the third touch mode (`touch_mode = pad`, Controls -> Touch mode: Tap / Trackpad / Buttons) and take every touch, so tapping the game is off in that mode; they hide while a controller is used. controls.ini: `touch_opacity`, `touch_scale`, `pos_<KEY>`.
- 2026-11-24, app icon: original art (red shotgun shell with brass base, dark backdrop), drawn by `tools/make_icon.py` into `launcher/icon/`; `package_apk.py` puts it in place of Godot's icon at every density. The user asked for the Steam icon; declined for the APK (game artwork, hard rule). Instead, setup takes the game's own icon (largest RT_ICON, 256 px PNG) from the player's .exe into `game_icon.png` in the app folder, and the Game page offers "Add to home screen": a pinned shortcut with that icon that starts the game directly (LauncherActivity, action `com.buckdroid.roulette.PLAY`). The icon never leaves the phone.

## Multiplayer (recon 2026-11-24)
User decision: peer-to-peer online play by room code, local Wi-Fi play and an in-game chat; no Steam cross-play. Recon: the game uses only GodotSteam lobby and P2P packet calls (no Godot high-level multiplayer), host-centred, with its own copy/paste lobby ID, so the network layer can live entirely in our Steam replacement. Plan, security and steps: docs/MULTIPLAYER.md.
- 2026-11-24, multiplayer spike passed: WebRTC plugin (built from source) loads on 4.6 on PC and phone; phone-PC direct data channel over Wi-Fi works (14 ms median round trip, 12 MB/s). Details in docs/MULTIPLAYER.md.
- 2026-11-24, multiplayer works on the local network: phone hosts, PC joins, match in sync (user confirmed). BuckdroidNet behind the Steam stub; details in docs/MULTIPLAYER.md.
- 2026-11-24, online multiplayer by room code works: phone on mobile data hosted, PC on home Wi-Fi joined directly through public encrypted signalling. Lobby ID shown as text on the lobby screen.
- 2026-11-25, multiplayer table performance (user away; *choice* = decided by Claude). Phone in a 2-player match:
  about 49 fps, GPU 19-20 ms, thermal headroom up to 0.87 (single player holds 60). PC measurements with phone
  settings (Mobile renderer, mixed shadows, 16-slot atlas), match on two PC copies:
  - The table scene has 10 shadow-casting lights; the shadow pass was 2.1-3.7 million triangles per frame against 0.14
    million for the visible picture, redrawn every frame because the players' models always animate.
  - *choice* Outdoor DirectionalLights (moon, wall; 4 cascades each) hidden while the camera is inside the club: no
    visible difference from six directions including the window; GPU 2.5 -> 1.9 ms, shadow triangles 2.1 -> 1.7 M.
  - *choice* mixed mode: the club's strong lights get dual-paraboloid shadows in the multiplayer scene (the cube rule
    protects the dealer's face, and there is no dealer): about 30% fewer shadow triangles; only soft falloff in a few
    dark corners differs. PC "cube" mode keeps the original look.
  - Tried and dropped: mesh_detail / LOD (about 1% fewer shadow triangles), excluding the street's geometry from the
    indoor lights' shadows (Godot already culls it: no change).
  - *choice* The room's geometry (walls, pipes, radiators, ceiling) left out of the five table fill lights' shadows via
    shadow_caster_mask: identical screenshots from five directions; with the two changes above the shadow pass went
    from 2.12 to 1.36 million triangles per frame (PC GPU 2.5 -> 1.9 ms). The table lights' shadows themselves stay:
    without them up to a quarter of the table view changes. The outdoor wall light is a SpotLight3D whose flicker
    animation turns it back on: now re-hidden every frame while inside.
  - CPU: no game script or animation is measurably expensive (procscan, animscan, treescan); the phone's higher CPU in
    the match is most likely the renderer recording the shadow passes, which the changes above also reduce.
  - Not measured on the phone yet (it was disconnected): next heat run in a multiplayer match.
- 2026-11-25, launcher quick update (*choice*): convert_status.json now records a fingerprint of the app's payload
  (Converter.payloadHash over assets/payload). When the launcher opens and the converted game carries older scripts,
  it rewrites game.pck with the new res://buckdroid/* files, autoload list and extension list, copying every game file
  unchanged (no texture conversion, no game file needed), with the usual progress bar. The home-screen shortcut goes
  through the launcher in that case. Built, not yet run on the phone (disconnected).
- 2026-11-25, nickname (*choice*): multiplayer.ini (nickname, chat on/off; values keep their case), launcher Game tab
  "Multiplayer" card (name box, chat switch, privacy note). Checked on the PC: the name reaches BuckdroidNet.
  Chat UI deliberately not built while the user was away: touches on a chat box would also reach the game's own
  input handling (the touch adapter turns touches into mouse events the game reads in _input first), so it needs an
  input design and phone testing.
- Waiting for the phone: install .work/buckdroid.apk; the launcher then updates the game's scripts by itself (quick
  update), which brings the multiplayer table optimizations; then a multiplayer heat run.
- 2026-11-25, multiplayer heat run after the optimizations (11 min, 2 players): 57 fps average (from 48), 78% of the
  time at 60 (from 11%), GPU 15.9 ms (from 20.4), CPU 19.7 ms (from 28.9); thermal headroom still rises to 0.91 with
  status 2 (moderate) after about 10 min. Heat guard level made a setting, default 0.90 (was a fixed 0.95, never
  reached). Phone-side A/B in a match (test driver on the phone): GPU 14.0 ms as is; shadow atlas 2048 12.6 ms (-10%,
  no hitch, shots look the same); soft shadow quality 1 10.6 ms (-24%, shots look the same, but changing it at run
  time recompiles shaders: 3.5 s freeze); 3D scale 0.85 / 0.75: -3% / -6%; all shadows off 11.0 ms.
- 2026-11-25, look-around on touch (user request). The game's free look: hold "free look toggle" (right mouse button,
  or a controller's left trigger, axis 4), then mouse motion or the left stick turns the camera (MP_UserCameraLook);
  on release the camera eases back. BuckdroidTouch: two fingers send the action and one mouse-motion event per frame
  from their average movement (look_speed, default 1.0); a tap the first finger had not delivered yet is dropped.
  TouchPad (Buttons mode): a finger on an empty spot = left trigger + floating left stick. Checked on the PC with a
  simulated two-finger drag mid-match (camera turned, then returned).
- Heat recon options (phone numbers above): the remaining GPU load is mostly lighting with soft shadow filtering, not
  pixel count (3D scale 0.75 saves only 6%). Invisible-in-screenshots savings: shadow atlas 2048 (-10%) and soft
  shadow quality 1 (-24%, must be set at start: switching mid-game recompiles shaders). Frame-rate caps cut GPU work
  roughly in proportion. Proposed: heat guard steps shadow resolution first, then frame rate, resolution last;
  optional "cooler shadows" setting (soft 1 + atlas 2048).
- 2026-11-25, heat (user choice: both). Heat guard steps, cheapest-looking first: (1) shadow atlas halved,
  (2) fps limit 50, (3) fps limit 40, (4+) 3D scale -10% per step to 70%; one step per 10 s while hot, one back per
  minute once cooled, never above the player's own limits. Each step checked on the phone (forced through the test
  hook force_step). Launcher "Cooler shadows" switch (Graphics -> Picture): sets shadow softness 1 and shadow detail
  2048 (about -30% GPU in a multiplayer match, screenshots look the same); off by default.
- 2026-11-25 (user away; *choice*): soft shadow quality 1 in the multiplayer match compared on frozen PC frames (5 views): 8-15% of pixels change by more than 12 levels, and zoomed in the item shadows on the table come out darker with a different pattern: visible, so it stays an option (Cooler shadows), not a default. Overhead light hit1 shadow off: identical frames (built in). Table lights not lighting the room: 9-62% of the picture changes (rejected).
- 2026-11-25 (*choice*): Android 15+ per-view refresh votes. The remaining 120 Hz bursts while touching (see the 120 Hz
  notes above: the touch-boost opt-out does not cover view-based voting for target SDK 35+) matter more now that
  multiplayer is played with two-finger looks and the on-screen pad. FrameRate.java sets
  View.REQUESTED_FRAME_RATE_CATEGORY_NORMAL on every view of the game window (on create, resume and window focus;
  engine patch 46-0012). Built, not yet checked on the phone (needs a SurfaceFlinger log while touching).
- 2026-11-25: invisible-change candidates for the multiplayer table are exhausted on the PC (lobby/menus already cheap;
  scripts, physics, animations not measurable; pixel count barely matters on the phone). What is left visibly changes
  the picture and stays optional (Cooler shadows) or automatic only when hot (heat guard). Next on the phone: install
  .work/buckdroid.apk (launcher quick-updates the scripts), a multiplayer heat run, and a SurfaceFlinger check that the
  display stays at 60 Hz while touching.
- 2026-11-25: refresh rate during a multiplayer match after patch 46-0012, 3 min over USB while the user played by touch: 31 of 36 samples at 60 Hz, 5 at 120 Hz (before: 20-25 of 37 at 60 Hz). Better, not fully gone.
- 2026-11-25 match 3 (latest build, phone on USB charging for the refresh log, 6 min): 58.4 fps, 84% at 60, lowest 5 s average 43, GPU 14.5 ms; headroom 0.63 -> 0.92 in 6 min (charging adds heat); the heat guard took step 1 at 0.91 (shadow atlas 2048) as designed. Occlusion culling considered (user question): Godot already frustum-culls; visible draws are ~150 and occlusion culling does not apply to shadow passes, so little to gain.

## Heat cause (2026-11-25, measured on the phone in a multiplayer match)
- GPU at 629-680 MHz, ~83% busy (single player at 60 fps: 366 MHz, its lowest step, ~75% busy). Power rises steeply
  with clock and voltage, so the match's roughly doubled GPU work per frame shows up as heat.
- CPU: VkThread (Godot's game loop and render recording) about one full core; AudioTrack 10%; our networking < 1%.
  simpleperf (per-app, debuggable build): VkThread time split ~50% Godot, ~21% Adreno driver, ~11% libc; some zip
  central-directory lookups (libandroid_runtime) every frame - to be identified once the engine has symbols.
- Recon (Arm's 2025 Godot mobile posts, Android/The Forge Godot Vulkan story, Qualcomm guides): render-pass and
  shader fixes (load/store ops, specialization constants, low-attenuation light skip, FP16) are already in 4.6; Arm
  lists soft shadows for all lights and directional shadows as still "not optimal for mobile" - matching our A/B where
  soft shadow filtering is the largest single GPU cost.
- Engine fix (*choice*, every platform, picture identical by construction): omni shadow lookups are skipped for
  surfaces facing away from the light (N.L <= 0 means that light adds nothing there), except for materials whose
  lighting reaches back faces (wrap/toon diffuse, toon specular, backlight, transmittance, rim, clearcoat, custom
  light()) and lights with a size. Patch 46-0013 (pending build and phone measurement).
- 2026-11-25, GPU split on the phone in a match, measured as GPU load = clock x busy (the earlier ms numbers hid
  savings because the GPU clocks down when work is removed). Base 527-531 (629 MHz). 3D scale 50%: 381 (-28%).
  Shadow atlas 2048: 474 (-10%). All shadows off: 157 (-70%, 231 MHz). Lights at zero energy: no change. Five table
  fill lights' shadows off: 211 (-60%). Room light + overhead light shadows off: 470 (-11%). Soft shadow quality 1:
  483 (-9%). Animations frozen: 491 (-8%; the players' scripted sway still moves). So the heat is the five table fill
  lights' shadow maps being redrawn every frame (10 dual-paraboloid passes over players, table and items), not the
  per-pixel sampling.
- Patches 46-0013 (back-facing omni shadow lookups skipped) and 46-0014 (Android: unchanged custom cursor updates
  skipped; the game set its cursor every frame, which did Java asset lookups each time, ~4% of the game thread):
  installed; no measurable change in GPU clock; game thread ~101% of a core over 10 s.
- 2026-11-25, shadow fix (user choice: lighter shadow meshes first). Simplified shadow meshes (ImporterMesh.
  generate_lods, half the triangles, 32 casters, 111k -> 56k triangles) measured on the phone: load 540 -> 530 (-2%):
  triangles are not the cost; removed again. The cost is memory traffic: the ten table-light shadow passes per frame
  each write their 32-bit atlas region. 16-bit atlas: load 540 -> 353 (-34%), GPU ~640 -> 485 MHz, table view
  identical (0.08% of pixels). Single player: no load difference (cached shadows, 282 vs 277) and the dealer's face
  was the reason for 32 bits on 4.1, so *choice*: 16-bit atlas only in the multiplayer match (BuckdroidRender #7).
- 2026-11-25 unplugged multiplayer run with the 16-bit match atlas, started cool (~33 C), 11 min: 59.2 fps (88% at 60, lowest 5 s 45), headroom 0.62 -> 0.82 at 6 min -> 0.86 at 10 min, max 0.88, thermal status max 1 (the run before the change: 0.90 at 10 min, max 0.91, status 2). Heat guard did not need to act.
- 2026-11-25 CORRECTION: the 16-bit match atlas does not save 34%. A match that starts with the 16-bit atlas measures load 516 (32-bit: 527-531), about -2%. The 353 came from switching the atlas mid-match (cause unclear; on the PC shadow drawing continues normally after the switch). The cooler unplugged run is mostly the cooler start (0.62 vs 0.66) and run-to-run variation. 16-bit match atlas reverted (not worth the 4.1 face-shadow risk for ~2%). Still true: the table lights shadow redraws are ~60% of the load; neither triangles nor bit depth is the cost; next: fewer shadow passes.
- 2026-11-25: per-light check of the five table lights' shadows (optimizer paused, frozen frames, 3 views): every one
  shows somewhere (1-9% of pixels slightly, up to 1.8% strongly; light 2 visibly shapes the briefcase), so none is
  removed. Engine patch 46-0015: the shadow-update budget interval is read at run time. Heat guard step 2 = moving
  shadows every 2nd frame. Measured on the phone in a match, both directions: no step 527, step 1 (half atlas) 471
  (-11%), step 2 (+ every 2nd frame) 430 (-18%), back to 472 / 527.
- 2026-11-25 lobby ID fix (tester report: "clipboard does not contain a valid lobby ID"): the game only accepts an 18-character pasted ID (a Steam lobby ID); ours had 16 digits, so pasting never worked (tests had called join_lobby directly). Lobby IDs are now 18 digits; on the lobby screen the clipboard is cleaned to the bare digits when the app regains focus (only text made of digits and spaces/dashes with exactly 18 digits; read only then, since Android shows a notice on every clipboard read); a "TYPE A LOBBY ID" box with the number keyboard joins through the game's own join_lobby; the ID is shown in groups of three. Tested on the PC over the internet path: pasted with spaces and typed both join.
- 2026-11-25 chat and all-mode lobby controls (user request while a tester tried the build): in-game chat (BuckdroidChat,
  details in docs/MULTIPLAYER.md). Our boxes take their taps before the game turns them into clicks. Buttons mode: the
  on-screen pad passes every tap through on the menu and lobby screens (so the game's paste/join/lobby buttons work) and
  taps on our boxes during a match. Tested with two PC copies over the internet path: lobby and match, both directions,
  unread count and popup; layout checked in screenshots.
- 2026-11-25 tester report after a real match with a friend abroad ("ran really well", ping good but noticeable; the
  on-screen buttons did nothing back in the lobby after the match). Lobby: the game gives the first lobby button the
  controller focus only when a lobby is joined or left; coming back from a match reloads the lobby screen while still
  in the lobby, so nothing had the focus and the d-pad had nothing to move from (reproduced on the PC). BuckdroidBoot
  now selects the game's own first lobby button (GetFirstUIFocus) when the controller is in use and nothing has the
  focus (tested on the PC and the phone). Latency, three fixes on our side (the distance itself stays):
  1) the game reads one packet per frame; the rest of a burst waited a frame each. With read_backlog (multiplayer.ini,
  default on) waiting packets go to the game's own read_p2p_packet() later in the same frame, up to its
  PACKET_READ_LIMIT; 2) BuckdroidNet receives before every game script (process_priority -1000): packets waited 1-2
  frames before, 0 now (PC match measurement); 3) Android's low-latency Wi-Fi mode while in a lobby (NetLatency.java,
  WAKE_LOCK permission, engine patch 46-0016; the phone's Wi-Fi otherwise dozes between sparse packets). Ping (heartbeat
  round trip, smoothed) now shows in the performance overlay while in a lobby.
- 2026-11-25 tester report on 1.0.0 (Buttons mode on the S24 Ultra): the keyboard closed at the first letter typed in the
  chat; the chat could not be scrolled. Cause of the first: MP_ControllerManager stores every newly focused control
  as previousFocus and, while the controller is active (always in Buttons mode), releases it on the next mouse motion
  or click; reproduced on the PC (controller press, focus the chat field, one mouse motion -> focus gone). Fix: when
  one of our boxes gets the focus, the game's previousFocus is set back to its own last control; plus a safety net that
  takes the focus back while the chat is open (max 3 times in 2 s, logged). Found on the way: the game's input map has
  no ui_text_submit keys, so Enter never sent; our text fields now handle Enter themselves (also the lobby ID box).
  Chat list: ScrollContainer, 100 messages, finger drag in Tap/Buttons (overlay touches) and Trackpad (a finger put
  down on the list), stays where the reader is when new messages arrive. Tested on the PC (lobby and match, two copies);
  the phone was not connected for a phone run.
- 2026-11-25 the keyboard fix above was not it (tester: still closes). The phone log showed no focus change, only the
  game asking Android to hide the keyboard right after the keyboard sent a key event. Cause: the game binds Backspace to
  ui_cancel (and has no ui_text_* keys); LineEdit ends editing on ui_cancel and hides the keyboard; Samsung's keyboard
  sends Backspace by itself while composing/correcting. Fix: BuckdroidKeyGuard (last child of the root, so first in
  _input) hands keys to BuckdroidChat while one of our fields is edited, which edits the field itself. Phone check
  (release engine, Buttons mode, scripted keys): keyboard shown at the tap and still up after typing and two
  Backspaces; only the test's quit hid it.
- 2026-11-25 tester reports: (1) Buttons mode, after taking the items nothing could be selected and "shotgun" stayed
  shown: the phone log shows "granting perms" (the player's turn) and 0.3 s later the chat safety net taking the focus
  back for the chat field (the chat was open). The safety net is removed (the keyboard cause was Backspace=ui_cancel).
  (2) v1's mouse pointer vanished around the intro: Godot's Android display server never shows a hidden pointer again
  (cursor_set_shape returns early for the unchanged shape, and checked mouse_mode before updating it); the game's
  frequent cursor-image calls hid this until engine patch 46-0014 skipped unchanged ones. Engine patch 46-0017 forces
  the pointer back when the mouse mode leaves hidden/captured. Not reproducible without a real mouse on a phone.
  (3) user request: Export logs in the launcher (LogExport.java).
- 2026-11-25 crash at match start on the 1.0.0 release build (tester): "data.tree is null" then SIGSEGV in a
  SceneTreeTimer create_timer call from a resumed GDScript coroutine. The game's MP_LightFlicker asks get_tree() for a
  timer after its scene was left (seen before on the PC as a harmless script error). Debug engines catch a method call
  on null; Godot 4.6 release builds skip that check for validated native calls and crash. Engine patch 46-0018: release
  builds check the object (get_validated_object) and end the function with a logged error, as debug builds do. A
  phone-hosted match against a PC copy started and ran 70 s on the new build (the race did not occur in that run).
- 2026-11-25 trackpad cursor: in multiplayer it followed a leftover single-player CursorManager (always hidden); now it
  follows the game's mouse mode there. Trackpad moves carry a speed so the game's controller code switches back to the
  mouse. Tested on the PC (match and lobby) and with a scripted phone run (lobby).
- 2026-11-25 end of day: all three touch modes (Tap, Trackpad, Buttons) tested by the user in a phone-vs-PC match on the
  1.0.0 release build; chat, item selection and the trackpad cursor work. Pushed. Likely cause of the repeated "trackpad
  cursor gone" reports right after installs: the game reopened from recent apps runs before the launcher's script
  update (Play) and still had the old scripts. Next: a startup check in the game activity that sends the player to the
  launcher when the scripts are out of date (user: later).
- 2026-11-26 stale-scripts safeguard (StaleScripts.java + engine patch 46-0019): GodotApp checks convert_status.json's
  payload against Converter.payloadHash before super.onCreate; if different, it opens the launcher (PLAY + an
  after-update extra), finishes and ends the :game process before the engine starts; the launcher refreshes the scripts
  (onResume) and starts the game when done. Tested on the phone: normal start unchanged; with the status marked out of
  date, opening the game from recent apps went launcher -> update -> game, status payload current again.
- 2026-11-26 tester reports + request: pad dead after using the chat (no control had the focus after the chat field let
  go; chat.gd now gives the focus back to the game's last control while a controller/pad is in use); Back and the
  pad's MENU did not leave multiplayer (the MP scenes read "exit game" as an event in _unhandled_input; BuckdroidBack
  now opens the match's in-game menu with an event and leaves the lobby with MP_LobbyUI.ExitToMainMenu); a house
  button at the top left for Tap/Trackpad. Short lobby codes (Crockford base32, 12 chars). PC tests: 2000 code round
  trips, join by lower-case code, copy button copies the code, in-game menu + chat + focus back to Continue,
  disconnect -> lobby, lobby back twice -> menu.
- 2026-11-26 match with v1 on the code build: no bugs. Report: "Copy lobby ID" and "Invite friends" copied the
  18 digits. Invite: the Steam stub copied str(lobby_id); now the code. Copy: the first version watched the game's
  "copied" message text, which did not catch it on the phone; now our handler is connected to the game button's
  pressed signal (after the game's) and writes the code 0.2 s later. PC test with the clipboard cleared before each
  press: both buttons leave the code. Ready for release (user).
- 2026-11-26 tester report: realme RMX3963 (Dimensity 6300, Mali-G57 MC2, 1604x720) at 15 fps. Its log: the session ran
  at 100% 3D resolution with 2048 shadows and a 30 fps cap (75% and the performance log were set afterwards), so no
  frame data yet. Added graphics presets at the top of the launcher's Graphics page (High = the defaults, Medium,
  Low; Custom when edited by hand). Reporter logs stay out of git (they hold the player's name and IDs).
- 2026-11-26 presets measured on the S24 Ultra (release 1.0.1, single player, same scene and moment, heat guard off,
  15 s windows, GPU load = clock x busy): High 60 fps, 956 MHz x 79% = 754; Medium 59.5 fps, 515 x 70% = 362 (-52%);
  Low 30 fps (its cap), 231 x 49% = 113 (-85%); Low at 60 fps 319 x 73% = 232 (-69%: the picture alone). The game
  logged every preset value (render scale, shadow atlas, refresh, mesh detail). Screenshots: same look, Low slightly
  softer. Version 1.0.1 (code 2), since 1.0.0 is published.
- 2026-11-26 1.0.2 (versionCode 3): two crashes from a tester (Xiaomi 23124RA7EO, Adreno 610, Android 15). Death
  crash: newer_engine.gd's clear-colour restore re-deferred itself inside the message-queue flush while no scene was in
  (death.tscn changes scene from _ready) -> queue full -> segfault in CallQueue::statistics(); symbolized with the
  unstripped release lib and reproduced on PC with the test driver (gotoscene main, then death). Editor crash:
  getInsetsController() before setContentView on HyperOS. Phone not used (busy with another project).
- 2026-11-26 1.0.3 (versionCode 4): two testers (Samsung S24 Ultra, Android 16; Huawei ANG-LX1, Android 10, another
  country) could not join each other. Logs: the host never saw the join; the Huawei's black-screen sessions left empty
  logs (no flush in release builds). Changes: 4th broker on 443 (shiftr.io public login; checked from PC: none of
  EMQX/HiveMQ/Mosquitto/Eclipse answer on 443), background DNS for the IPv4 retry, 10 s connect limit, join
  diagnostics, log flush override also applied on app update. Verified: two PC copies join over the internet room
  (no LAN), and a fake broker no longer blocks polling (worst poll 14 ms). Not verified: the testers' networks.
- 2026-11-27 1.0.4 (versionCode 5): the 1.0.3 logs showed both testers reaching all 4 brokers (meeting step fixed);
  the Huawei's log stopped right after "joining a lobby / broker connected" (before create_offer returned) and, as
  host, before "a player is connecting" (set_remote_description). libdatachannel's setLocalDescription gathers
  candidates synchronously and libjuice resolves the STUN host with getaddrinfo on that thread. Fix: resolve STUN
  hosts with IP.resolve_hostname_queue_item (IPv4, 6 s) at host/join and pass "stun:<ip>:<port>". Verified on PC:
  internet join 3/3 (one earlier failure: same-PC hairpin flakiness), and with unresolvable STUN names no hang (join
  fails with the game's error). Not verified: the Huawei network itself.
- 2026-11-27 open issue (parked by the user): with 1.0.4, Alpha and Niko still could not connect, but the user's own
  phone and Alpha's played together fine online, so the problem is specific to Niko's phone or network (Huawei
  ANG-LX1, Android 10, GMT+4). Next time: get Niko's 1.0.4 logs. They now show the STUN lookups, a line before each
  WebRTC call, and "direct connection failed" with its state. If the log stops right after "starting the
  connection" / "a player asks to connect", the freeze is still inside the WebRTC library (then look at libjuice's
  socket setup and interface listing on Android 10 / EMUI); if it says "direct connection failed", his network blocks
  direct paths and only a TURN relay could help.
- 2026-11-27 open issue: v1 (HONOR JMS-L09, Android 15, Tap mode, hosting) could not act after being shot and revived
  in a match (turn passed to him, nothing for 2.5 min, chat still worked, both players quit). Being revived alone does
  not cause it (3 revives earlier that evening were fine). Our touch path is not the blocker (chat taps went through),
  so one of the game's click conditions (MP_InteractionManager: major_permission_enabled, !camera_look.looking_active,
  cursor.cursor_visible for hover, menu) stayed off. 1.0.5 logs "tap in match: ..." with those flags when they change;
  the next report names the stuck one. Suspects: MP_CursorManager.SetCursor ignores cursor_visible while
  checking_options (menu open) is true; the turn is granted before the revive finishes.
- 2026-11-30 1.0.6 (versionCode 7, committed, not pushed): voice chat (src/net/voice.gd, details in docs/MULTIPLAYER.md
  "Voice chat"). Mic button with the friend's icon (white outline added at load), tap-to-switch (default, loudness
  gate) or hold-to-talk, speaking icon on match name tags and in the lobby list, launcher settings (voice, voice_mode,
  voice_volume), engine patch 46-0020 (RECORD_AUDIO + OpenSL voice-communication preset). Verified on PC with two
  copies over the internet room and a test tone: 50 frames/s, no late frames, ping unchanged, playback catches up
  after the match-load hitch (queue 1-3 frames), icon spacing right for "Alice" and an 18-letter name. Not verified:
  a real phone (mic permission prompt, the preset, echo with the speaker), a real voice, 3-4 players.
- 2026-12-01 1.0.7 (versionCode 8, committed, not pushed): controller guard (src/input/controller_guard.gd,
  BuckdroidPad) after a user's report that controller input once stopped working (no logs). From the game's
  ControllerManager / MP_ControllerManager / MP_UserCameraLook: focus lost or on a hidden control while the controller
  is active (the game's SetPrevFocus grabs only once per mode switch), previousFocus freed (script error on every
  press), free look left on when its release was missed (camera captured, checkingForInput false), sticks not centred
  after an unplug or app switch. Each is undone; the lobby-only focus fix moved out of boot.gd. Find button: joypad
  Back (device 15 = on-screen FIND, new crosshair button in TouchLayout/TouchRenderer), F on a keyboard. Test driver:
  padstate, padbreak <nofocus|hidden|freed|look>. Verified on PC: menu (all three focus breaks recovered by one d-pad
  press, find from mouse mode), two-copy match (look stuck ended after 0.5 s and checkingForInput restored, find showed
  the game's brackets). Not verified: a phone, a real controller, the on-screen FIND button (Java, needs the phone).
- 2026-12-02 1.0.8 (versionCode 9, committed, not pushed): widescreen option (src/render/widescreen.gd, graphics.ini
  widescreen, default off). content_scale_aspect = expand; root canvas_transform and game CanvasLayer offsets move the
  2D layout to a centred 960-wide area; top-level anchored controls get their 960 box back; full-screen ColorRect/Panel
  layers (post-processing passes are ColorRects scaled 4.87x, under Camera/post processing) are widened;
  mouseRaycastVector shifted. Test driver: winsize, aspect, viewinfo, fullrects. PC-verified at 1170x540: menu centred,
  filter over the full width, intro, lobby, two-copy match (controller brackets exactly +105 px on the same table
  square), a tap on the centred MULTIPLAYER opened the lobby. Note for tests: the game resizes its PC window to its own
  setting, so set the size with `winsize` after start; a `wait` across a scene load can end in the load's first frame.
  Not verified: a phone (cutout side: the game activity uses shortEdges, so the picture should reach both edges),
  single-player table and death screens (pictures stay centred, 3D at the sides), the dealer table's 2D prompts.
- 2026-12-02 release prep: the user asked to release everything since 1.0.4 as **1.0.5** (versionName 1.0.5,
  versionCode 10, above every dev build). Phone test (S24 Ultra, release APK installed over 1.0.4): the launcher
  updated the converted game by itself after the update; widescreen fills 2340x1080 edge to edge (viewport 1170x540),
  the menu and lobby centred; voice: phone received ~3000 tone frames from a PC joiner with 0 late, speaking icon on the
  name tag; mic: Android's permission prompt appeared, after Allow the phone captured and the PC got 427 frames of
  the user's voice, no preset warning; free look left on by stray touches was ended by the controller guard; FIND button
  drawn above A. The game activity is not exported: start dev runs with the PLAY intent on LauncherActivity. Test
  driver taps now map through canvas + screen transforms (widescreen-safe). Phone restored (game.pck checksum, config).
  Not verified: find on the player's own turn on a phone, echo with the speaker, 3-4 players.
- 2026-12-04 1.0.6 (versionCode 11): Niko's online freeze fixed with the cause found in the Machine Party port: mbedtls
  reads /dev/random for the DTLS certificate on Android and it blocks forever on his pre-5.6 kernel (Huawei ANG-LX1,
  Android 10). native/patches/mbedtls-android-urandom.patch (copied from Machine Party) applied and checked by
  native/build_webrtc.bat; both Android libraries rebuilt (mbedtls + libdatachannel deleted first); both .so and the
  APK's copy: /dev/urandom present, no "/dev/random\0". Run build_webrtc.bat from Git Bash (`cmd //c`): from
  PowerShell it fails at once ("\Windows was unexpected") because of a stray quote in the user's PATH. Phone test
  (S24 Ultra, 1.0.6 installed over 1.0.5, internet room only): phone hosting, PC joined in 0.5 s (ping 41 ms); PC
  hosting, phone joined in 0.5 s (ping 57 ms). The S24's newer kernel never blocked anyway, so this shows the patched
  library works; Niko's phone is the real proof. Phone restored.
- 2026-12-04 1.0.7 (versionCode 12): Niko confirmed 1.0.6 fixes his online freeze (his log: connected over the
  internet in 1.6 s). Touch-only input loss: (1) game bug, MP menu closed with CONTINUE leaves MP_MouseRaycast picking
  off (only the "exit game" key restores it); Niko's log shows menu open/close by tap, then 2 min of dead taps until
  kicked. controller_guard turns picking back on when the menu is closed (test driver: menucontinue, raystate).
  (2) touch_adapter forgot nothing on lost lifts: stale finger -> every tap a look -> "suppress until all up" forever;
  now reset on canceled touches / focus loss and stale fingers (3 s) dropped (test driver: fingerdown, touchcancel,
  touchstate). Both reproduced and fixed on PC; not phone-tested.
- 2026-12-04: on the user's word the release is **1.0.6** (versionCode 13), holding the online fix and the touch fixes
  (built as 1.0.7 code 12 first; never released). Niko's test build was 1.0.6 code 11; 13 installs over it.
- 2026-12-17 1.0.7 (versionCode 14): joins failing with "something unexpected happened" (tester Kein, Honor AMG-AN00,
  app 1.0.4, and others): the host answers, then no direct path. Added the relay through the room servers, public IPv6
  candidates, addresses in repeated offers/answers, and the time limit counted from the host's answer (details:
  docs/MULTIPLAYER.md "Relay", CHANGELOG). Tested with two PC copies only. Not verified: on a phone, on the testers'
  networks, a whole match over the relay, 3-4 players with a mix of relayed and direct.
- 2026-12-24: 1.0.7 is published on GitHub (v1.0.7, 2026-12-17; the APK's checksum matches the local build). No code
  changes.
- 2026-12-26 1.0.8 (versionCode 15): matches in which a player could no longer do anything (Kein's two 1.0.7 logs). A request
  that reached the host too early was ignored and the player waited for good; `src/net/match_guard.gd` holds such requests and
  gives control back after a lost one (details in CHANGELOG and MULTIPLAYER). PC-tested with two copies, direct and
  relay; not phone-tested. Open: the item-picking stall with one particular other player (their log is needed). The "dripping
  water" report is the game's own rare ice machine event. Pushed 2026-12-26.
