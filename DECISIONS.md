# Decisions

## 2026-11-24 · Touch path: iOS 27 dtuhidd (CoreDevice UniversalHIDService)
- **Decision:** Inject touches as raw HID reports to `dtuhidd`, service 257 (`mainTouchscreen`): 58-byte report, ID 0x09, up to 5 fingers, live down/move/up.
- **Why:** Real multi-touch, hold and drag with no jailbreak, no WebDriverAgent, no signing. Same daemon on the iPhone and the iOS 27 simulator.
- **Rejected:** WebDriverAgent (no live hold, 50-150 ms per action). iPhone Mirroring (one pointer). Simulator legacy Indigo HID (`SimDeviceLegacyHIDClient`): on iOS 27, dtuhidd suppresses it, and touches land only sometimes. An unknown Indigo target crashes the simulator's backboardd.

## 2026-11-24 · Two backends, one stdin protocol
- **Device:** `helper/` (Rust, idevice 0.1.68). USB tunnel -> RemoteXPC `com.apple.coredevice.hid.universalhidservice`. Needs a displayservice media stream running, or the phone drops touches silently.
- **Simulator:** `sim/simhelper.m` (Objective-C). Same XPC message over native XPC, opened like CoreDevice's `SimulatorCoreDevicePlugin`: `SimDevice lookup:` -> `xpc_endpoint_create_mach_port_4sim` -> `xpc_connection_create_from_endpoint` -> `xpc_connection_enable_sim2host_4sim`. Without the last call, dtuhidd drops the connection. No media stream is needed on the simulator.
- **Protocol:** `d <id> <x> <y>` / `u <id>` / `r` / `k`, with x and y as 0..65535 portrait-normalized. The Mac app can drive either backend.
- **Verified on simulator (iPhone 17, iOS 27.0):** tap, 1.2 s hold (context menu), drag (page swipe), 2-finger pinch (Maps zoom).

## 2026-11-25 · Mac app: Swift + AppKit, built by a shell script
- **Decision:** `app/` holds 3 Swift files. `app/build.sh` compiles them with swiftc into `app/Tapper.app`, builds both helpers and copies them into the app. No Xcode project.
- **Why:** smallest build. All private API work stays in the helpers, so the app needs no entitlements and no bridging header.
- **Rejected:** SwiftUI (AppKit gives raw key-down, key-up and mouse events with less code). An Xcode project (more files, nothing gained yet).

## 2026-11-25 · Simulator video: the same HEVC frames as the phone
- **Decision:** simhelper reads the simulator screen through CoreSimulator `SimScreen` (an IOSurface plus a per-frame callback, the API facebook/idb uses). It encodes each frame with VideoToolbox HEVC and sends `K`/`F` frames, as tapper-helper does.
- **Why:** the app has one video path (AVSampleBufferDisplayLayer), and the simulator tests that path before the phone is plugged in.
- **Rejected:** showing the IOSurface in the app directly (a second path that does not test the phone's decode). `simctl io screenshot` (slow).

## 2026-11-25 · Input model
- One key = one spot = one finger while the key is held. A quick press is a tap, and a long press is a hold. In PLAY mode the mouse is one more finger, so the user drags a game joystick with it.
- Finger ids go round robin, so a just-lifted id is not reused in the next report burst (tapper-helper merges bursts).
- The config stores key codes, not characters, so the physical key works on any layout. Shift, Control and Option can be bound (flagsChanged with device masks). Command stays with the menus.
- All fingers lift when the app loses focus, when the mode changes and when the helper stops.
- Mouse coalescing is off: each mouse move goes out at once, not once per display frame.
- Rotation (⌘R) turns the picture only. Bindings stay in native portrait coordinates, which the HID report uses.
- **Verified on simulator through the app (`Tapper --demo`):** edit-mode bind (click + key, saved to JSON), key tap, mouse page swipes both ways, video 1206x2622, marker alignment at 0° and 90°.

## 2026-11-25 · TouchLab: a test app on the iPhone, not part of Tapper
- **Decision:** `touchlab/` is a small iOS app (A B X Y buttons + joystick) that reports every touch phase to the Mac over USB (usbmux, loopback port 7777). `tapper-helper --probe` injects taps, a hold, 4 fingers, a joystick drag and rapid taps, and checks them against what the app received, on the phone's own clock (ping sync, best usbmux round trip ~0.4 ms).
- **Why:** proves that injected input lands like a finger, and measures Mac -> iPhone latency without a camera. Tapper itself needs no iPhone app.
- **Measured on iPhone 16, iOS 27.0.1, USB (2026-11-25):** 40/40 taps, position error max 0.18 pt. Mac send -> iOS touch event: p50 1.15 ms, max 1.89 ms. iOS touch event -> app: p50 10.9 ms (a finger has this part too). Lift -> touchesEnded: p50 19.4 ms. Hold 1.5 s seen as 1.513 s. 4 fingers in one report: 4/4, 0 ms spread. Drag: 0.06 pt end error. Rapid taps 20 ms/20 ms: 10/10.
- **Differences from a finger:** iOS reports majorRadius 4260 for injected touches (dtuhidd sets it; the report has no size field we know). Injected touches do nothing while the phone is locked, and cannot do edge gestures. The Home button works through the Indigo HID service (`b 12 64`).

## 2026-11-25 · BlueStacks-style controls: the overlay lives on the Mac
- **Decision:** the movable controls are drawn over Tapper's live mirror of the phone, as BlueStacks draws them over its emulator. iOS does not allow an overlay over other apps on the phone.
- **Joystick (⌘J WASD, ⌥⌘J arrows):** a binding with `stick: {keys: [up, left, down, right], radius}`. Keys held: the finger goes down at the center, then 20 ms (one display frame) later moves `radius` toward the keys, 8 directions, diagonals the same length. Directions follow the picture as shown (⌘R rotation). Edit: drag inside to move, drag the ring to resize, Delete removes. Its keys cannot also be tap keys.
- **Wi-Fi fallback measured (2026-11-25):** when the cable is out, the helper tunnels over Wi-Fi. Round trip to dtuhidd p50 11.3 ms, p95 61.6 ms, max 121.7 ms (USB: p50 1.8 ms, p95 3 ms). Use USB for games.
- **Verified on the iPhone (2026-11-25), Tapper app -> TouchLab, keys replayed by `TAPPER_DEMO_KEYS`:** J/K taps on A/B and both at once, joystick D/W/A and diagonals W+D, W+A, S+D, all within 0.31 pt. Each joystick touch starts at the center; the first move arrives 1-2 display frames later, also when two keys go down together (fixed: the second key no longer moves the finger before that frame).

## 2026-11-25 · Shooter controls, human spread, USB only
- **Aim (mouse look):** one aim area per layout (⌘L). ` toggles aiming (Esc and losing focus stop it): the cursor hides and is detached (CGAssociateMouseAndMouseCursorPosition), mouse deltas drag an aim finger from the area's center, and when the finger gets `radius` away it lifts and lands again at the center (like a thumb re-swiping). Speed 0.5x-3x. Mouse buttons are bindable spots (codes 1000+; right/middle click in edit, ⌘B for left) and press only while aiming; without aiming the mouse is a plain finger. Same model as BlueStacks' shooting mode.
- **Quick tap (⌘T):** a spot can lift after 50 ms instead of holding while its key is held.
- **Spread:** Control > Touch Spread (off, 2, 4, 6 pt) gives each touch-down a normal random offset (sd = that value, cut at 2.5 sd), like a human finger. It costs no time (one random draw). A joystick keeps its push distance exact: the whole stick shifts for that touch. For testing how the user's own games handle imprecise input.
- **USB only (user rule, 2026-11-25):** the helper refuses usbmuxd network devices; `tapper-helper --wifi-off` sets EnableWifiConnections and EnableWifiDebugging to false (domain com.apple.mobile.wireless_lockdown); done on the user's iPhone. CoreDevice's own network route (Xcode "Connect via network") has no CLI switch.

## 2026-11-25 · PLAY sends no video; landscape and shooter controls verified on the iPhone
- **Touch without video:** the audio half of the screen session alone unlocks dtuhidd (probe: 40/40 taps, Mac send -> iOS touch event p50 1.23 ms, hold, 4 fingers, drag, rapid taps all pass). So in PLAY on the iPhone the helper runs `--no-video` (the phone encodes no picture); EDIT restarts it with video (about 2 s). Control > Show Screen While Playing keeps video.
- **Landscape:** the phone streams landscape apps as a portrait frame with the content turned 90°, so ⌘R (picture rotation, bindings in native coordinates) is correct. Verified: TouchLab in landscape right, Tapper at 90°: J hit A exactly, D/W moved the stick right/up by 59 pt, W+D diagonal.
- **Aim/fire/spread verified (landscape):** aim finger lands at the area center, 20 mouse pt -> 20 phone pt, re-lands after the 98 pt edge, mouse down -> finger down; LMB pressed B and released; spread 4 pt over 10 taps: sd 2.8 / 4.3 pt, max 8.4 pt.
- **Test tooling:** `tapper-helper --launch <bundle>` restarts an app over the USB tunnel (no Xcode pairing needed). TouchLab drops its port listener after the phone sleeps; relaunch it with `--launch local.tapper.touchlab`.

## 2026-11-25 · Game profiles
- **Decision:** one JSON layout per game in `profiles/<name>.json` (bindings, rotation, spread), next to config.json, which keeps global settings and the current profile name. Profiles menu: switch, New, Rename, Delete (confirm), Export / Import a `.tapper.json` file to share. Imports fill missing fields and clamp values (`Layout.sanitized`). The first launch turns the old single config into a "Default" profile.
- **Why:** each game has its own button positions and orientation; a file is the simplest way to share a layout.

## 2026-11-26 · Layers, several spots per key, editor panel, human variance, BGMI profile
- **Layers:** a control has `layer` foot, vehicle or none (both). Caps Lock on = vehicle layer (its LED shows the state); toggling it lifts all fingers. Needed because BGMI's vehicle Back button sits inside the on-foot joystick's touch area, so one key cannot serve both at once.
- **Several spots per key:** a key presses every spot bound to it in the live layer (F taps Open, Get In and Drive; only the one the game shows reacts). The editor adds a spot instead of moving the old one. Spot fingers use source 20000 + binding index.
- **Editor panel:** an NSPanel beside the window in EDIT explains the steps and holds per-control (quick tap, layer, delete) and per-game settings: aim sensitivity slider (0.2-4x, also ⌘[ ⌘] in PLAY) and human variance slider (0-12 pt). It replaces the Touch Spread and Aim Speed menus.
- **Human variance:** per control a habit offset that random-walks with each press and is pulled back (x0.85), an anisotropic scatter on a per-control slant, 6% sloppier touches (x1.8), quick-tap length log-normal 35-110 ms. For testing the user's own shooter with imprecise input. Not built: anything aimed at hiding Tapper from a game's anti-cheat.
- **BGMI profile** (`profiles/BGMI.tapper.json`, 36 controls, rotation 90) measured from the user's layout 3 HUD and the vehicle "Button Controls" editor. Not yet run in a match.
