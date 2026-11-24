# Architecture

## Run
Install, first connection and all controls: [README.md](README.md). Build: `app/build.sh` (`app/build.sh install` copies to /Applications).

## Shape
```
Tapper.app (Swift, AppKit)
  keys + mouse -> finger allocator (5 fingers) -> "d id x y" / "u id" / "r" lines -> helper stdin
  helper stdout [tag u8][len u32 LE][payload]:  'S' status -> window subtitle
                                                'K'/'F' Annex-B HEVC -> AVSampleBufferDisplayLayer
  |- simhelper (Obj-C)     touch: XPC -> simulator dtuhidd       video: CoreSimulator SimScreen -> VideoToolbox HEVC
  '- tapper-helper (Rust)  touch: USB tunnel -> iPhone dtuhidd   video: displayservice RTP/HEVC (also unlocks touch)
                           USB only: network devices are refused. Buttons (Home...) via the Indigo HID service.
```
Coordinates on the wire are 0..65535 in the phone's native portrait orientation. Both helpers re-send held fingers every 50 ms.

## Files
- `app/main.swift`: Controller (helper life cycle, keys, mouse, edit mode, menu, `--demo`) and ScreenView (picture, markers).
- `app/Core.swift`: Config (JSON), rotation math, finger allocator, Helper process, `--selftest`.
- `app/Video.swift`: Annex-B HEVC to sample buffers.
- `sim/simhelper.m`: simulator backend. `helper/src/main.rs`: iPhone backend (also `--rtt N`, `--probe`, and `b <page> <usage> <1|0>` hardware buttons).
- `touchlab/`: TouchLab, an iOS test app (A B X Y + joystick) that reports each touch to the Mac. Not needed to use Tapper.

## Tests
- On the iPhone: open TouchLab, then `helper/target/release/tapper-helper --probe`. Build and install TouchLab: `xcodebuild -project touchlab/TouchLab.xcodeproj -target TouchLab -sdk iphoneos -allowProvisioningUpdates DEVELOPMENT_TEAM=<team> build`, then `xcrun devicectl device install app --device <id> touchlab/build/Debug-iphoneos/TouchLab.app`.
- `Tapper --bench [--home] [n]` / `--look file.png`: mirror round trip and phone snapshots.
- `Tapper --selftest` (build.sh runs it), `sim/simhelper.m` built with `-DSELFTEST`, `cargo test --release` in `helper/`.
- `TAPPER_CONFIG=<empty config> Tapper --demo`: binds key S to the Settings icon in edit mode, swipes the home screen both ways, taps S. Needs a booted iOS 27 iPhone 17 simulator on home page 1.

## Latency (iPhone 16, USB, measured 2026-11-25)
Mac send -> iOS touch event: p50 1.15 ms, max 1.9 ms. iOS then takes ~11 ms to the app, as for a finger. Mirror on the Mac: ~102 ms behind.
