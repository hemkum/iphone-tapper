# Tapper

Play iPhone games with a Mac keyboard and mouse, over a USB cable. Tapper shows the iPhone screen on the Mac, you place controls over the game (as in BlueStacks), and your keys and mouse become touches on the phone.

- **Tap or hold** a spot with a key. A quick-tap mode is there for toggles.
- **WASD joystick** (or arrow keys), 8 directions, starts at the stick's center like a thumb.
- **Mouse look** for shooters: aim mode turns mouse movement into camera swipes. Mouse buttons fire and scope.
- **Up to 5 fingers** at once.
- **Human-like spread** (optional): each touch lands a little off the spot, like a real finger.
- **About 1 ms** from the Mac to the phone's touch system, measured over USB.
- **USB only.** Tapper never connects to the phone over Wi-Fi.

## How it works

Tapper sends raw multi-touch HID reports to `dtuhidd`, the iPhone's developer touch service (Xcode's Device Hub uses the same service), through a tunnel over the USB cable. There is no jailbreak and no app on the phone. The phone accepts these touches only while a screen session is open, so Tapper keeps one open. Details: [ARCHITECTURE.md](ARCHITECTURE.md) and [DECISIONS.md](DECISIONS.md).

## Requirements

- A Mac with Apple silicon, macOS 15 or later.
- Xcode 26 or later (tested with Xcode 27.2), for the build tools and for the phone's developer disk image.
- Rust, to build the iPhone helper: `brew install rustup`, then `rustup default stable`.
- An iPhone with iOS 27 or later (tested: iPhone 16, iOS 27.0.1) with Developer Mode on: Settings > Privacy & Security > Developer Mode.
- A USB data cable (a charge-only cable does not work).

## Install

```sh
git clone https://github.com/hemkum/iphone-tapper.git
cd iphone-tapper
app/build.sh install
```

This builds `Tapper.app` with both helpers and copies it to `/Applications`.

## First connection

1. Connect the iPhone with the cable and unlock it.
2. Tap **Trust** on the iPhone and enter the passcode. Tapper cannot work without this pairing.
3. Open Tapper and press ⌘2 (iPhone). The window shows the phone screen and "iPhone: ready".
4. If Tapper says it cannot reach the touch service, open Xcode once with the phone connected. Xcode mounts the developer disk image that holds the service. A restart of the phone unmounts it again.

Keep the phone unlocked while you play: iOS ignores these touches on a locked phone.

## Set up a game

Open the game on the phone, then press ⌘E in Tapper (edit mode; the first start opens in it). For landscape games, press ⌘R until the picture is upright: the iPhone streams landscape apps sideways.

| Do this | To get |
|---|---|
| Click a spot, press a key | A spot that holds a finger while the key is held |
| Select a spot, ⌘T | Quick tap: lifts after 50 ms even if the key stays down |
| Right-click or middle-click a spot | That mouse button presses the spot while aiming (scope, ...) |
| Click a spot, ⌘B | Left click presses the spot while aiming (fire) |
| Click the game's joystick, ⌘J | WASD joystick there (⌥⌘J: arrow keys) |
| Click the camera area, ⌘L | Aim area for mouse look |
| Drag | Move a control. Drag a ring to resize a joystick or aim area |
| Select, Delete | Remove a control |
| Control > Touch Spread | Human-like spread: off, 2, 4 or 6 pt |
| Control > Aim Speed | Mouse look speed, 0.5x to 3x |

Press ⌘E again to play. Controls save at once.

## Profiles

One profile per game, in the **Profiles** menu: pick one to switch, or use New, Rename, Delete, Export and Import. Export writes a `.tapper.json` file you can share; Import reads one into a new profile. Each profile keeps its controls, picture rotation and touch spread. Files: `~/Library/Application Support/Tapper/profiles/`.

## Play

- Hold keys: their fingers stay down. WASD moves.
- **`** (the key left of 1) starts aiming: the cursor hides, the mouse turns the camera, left click fires, right click scopes. Press ` or Esc to stop.
- Without aiming, the mouse is one more finger: click or drag on the picture.
- While you play, the iPhone sends no screen picture (less work for the phone): the window shows the last picture, dimmed. Control > Show Screen While Playing keeps it live. Switching between edit and play takes about 2 s.
- Tapper must be the front app to get your keys. All fingers lift when it is not.
- The title shows the measured delay from a key press to the phone.

## Safety

- USB only: when the cable is out, Tapper stops. It never falls back to Wi-Fi.
- `/Applications/Tapper.app/Contents/MacOS/tapper-helper --wifi-off` turns off the phone's Wi-Fi connections to computers (Finder's "Show this iPhone when on Wi-Fi"). In Xcode, also turn off "Connect via network" for the phone.
- Every finger lifts when Tapper loses focus, when you switch modes, and when it quits.

## Test tools

- `touchlab/`: TouchLab, a small iOS test app (A B X Y buttons and a joystick) that reports every touch to the Mac. `tapper-helper --probe` uses it to check taps, holds, multi-touch, drags and latency on the phone's own clock. Build it with your own team: `xcodebuild -project touchlab/TouchLab.xcodeproj -target TouchLab -sdk iphoneos -allowProvisioningUpdates DEVELOPMENT_TEAM=<your team> build`.
- `Tapper --selftest`, `cargo test --release` in `helper/`, and the iOS Simulator backend in `sim/`.

## Status

Private, work in progress. Author: [hemkum](https://github.com/hemkum).
