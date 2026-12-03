# Tapper

Play iPhone games with a Mac keyboard and mouse, over a USB cable. Tapper shows the iPhone screen on the Mac, you place controls over the game (as in BlueStacks), and your keys and mouse become touches on the phone.

Tapper is experimental and distributed as source. It uses Apple developer interfaces that may change with iOS or Xcode updates.

- **Tap or hold** a spot with a key. A quick-tap mode is there for toggles.
- **WASD joystick** (or arrow keys), 8 directions, starts at the stick's center like a thumb.
- **Mouse look** for shooters: aim mode turns mouse movement into camera swipes. Mouse buttons fire and scope.
- **Up to 5 fingers** at once.
- **Human-like spread** (optional): each touch lands a little off the spot, like a real finger.
- **1.15 ms median** from Mac send to iOS touch event over USB in a November 2026 TouchLab test on one iPhone 16. Time for the app to receive the event was measured separately. [Test details](DECISIONS.md#2026-11-25--touchlab-a-test-app-on-the-iphone-not-part-of-tapper)
- **USB only.** Tapper never connects to the phone over Wi-Fi.

## How it works

Tapper sends raw multi-touch HID reports to `dtuhidd`, the iPhone's developer touch service (Xcode's Device Hub uses the same service), through a tunnel over the USB cable. There is no jailbreak and no app on the phone. The phone accepts these touches only while a screen session is open, so Tapper keeps one open. Details: [ARCHITECTURE.md](ARCHITECTURE.md) and [DECISIONS.md](DECISIONS.md).

## Requirements

- A Mac with Apple silicon, macOS 15 or later.
- Xcode 26 or later (tested with Xcode 27.2), for the build tools and for the phone's developer disk image.
- Rust with `cargo` on your `PATH`, to build the iPhone helper. On Homebrew, run
  `brew install rustup`, add `$(brew --prefix rustup)/bin` to `PATH`, then run
  `rustup default stable`.
- An iPhone with iOS 27 or later (tested: iPhone 16, iOS 27.0.1) with Developer Mode on: Settings > Privacy & Security > Developer Mode.
- A USB data cable (a charge-only cable does not work).

## Build and install

```sh
git clone https://github.com/hemkum/iphone-tapper.git
cd iphone-tapper
app/build.sh
```

The script builds and ad-hoc signs `app/Tapper.app`, then runs a local logic self-test.
With Rust installed, the bundle contains both the iPhone and simulator helpers.
For a local install, run `app/build.sh install`. It builds again and replaces
`/Applications/Tapper.app` with the new bundle. Remove that bundle to uninstall.

## First connection

1. Connect the iPhone with the cable and unlock it.
2. Tap **Trust** on the iPhone and enter the passcode. Tapper cannot work without this pairing.
3. Open Tapper and press ⌘2 (iPhone). The window shows the phone screen and "iPhone: ready".
4. If Tapper says it cannot reach the touch service, open Xcode once with the phone connected. Xcode mounts the developer disk image that holds the service. A restart of the phone unmounts it again.

Keep the phone unlocked while you play: iOS ignores these touches on a locked phone.

## Set up a game

Open the game on the phone, then press ⌘E in Tapper. The **Edit controls** panel opens beside the window and says what to do. For landscape games, press ⌘R until the picture is upright (the iPhone streams landscape apps sideways).

1. **Buttons:** click a spot on the phone picture, then press a key. That key now touches that spot: tap the key for a tap, hold the key to hold (the finger stays down exactly as long as the key). One key can touch several spots, for buttons that appear in different places (F: Open, Get In, Exit Vehicle). Right-click a spot for the right mouse button; ⌘B gives the clicked spot to the left mouse button (fire).
2. **Joystick and aim:** click the game's joystick, then ⌘J (WASD) or ⌥⌘J (arrow keys). Click the camera area, then ⌘L: the aim area, where the mouse swipes the camera. Drag a control to move it, drag a ring to resize it.
3. **Selected control:** "Quick tap" lifts after about 50 ms even when the key stays down (for buttons that must never hold). "Works in: Both / On foot / Vehicle" puts it on a layer.
4. **This game:** *Aim sensitivity* (Tapper's own mouse-to-camera speed, separate from the game's touch sensitivity; ⌘[ and ⌘] while playing) and *Human variance* (off: every touch lands exactly; on: each touch lands a little off, like a thumb - each button drifts and scatters on its own, quick taps vary in length).

Press ⌘E to play. Controls save at once.

**Layers:** Caps Lock off = on-foot keys, Caps Lock on = vehicle keys. Its light shows which. The same key can do different things in each (W walks on foot, holds Forward in a car).

An example BGMI layout (layout 3, button vehicle controls) is in
`profiles/BGMI.tapper.json`. Open it with **Profiles → Import**.

## Profiles

One profile per game, in the **Profiles** menu: pick one to switch, or use New, Rename, Delete, Export and Import. Export writes a `.tapper.json` file you can share; Import reads one into a new profile. Each profile keeps its controls, picture rotation and touch spread. Files: `~/Library/Application Support/Tapper/profiles/`.

## Play

- Hold keys: their fingers stay down. WASD moves.
- **`** (the key left of 1) starts aiming: the cursor hides, the mouse turns the camera, left click fires, right click scopes. Press ` or Esc to stop.
- Without aiming, the mouse is one more finger: click or drag on the picture.
- While you play, the iPhone sends no screen picture (less work for the phone): the window shows the last picture, dimmed. Control > Show Screen While Playing keeps it live. Switching between edit and play takes about 2 s.
- Tapper must be the front app to get your keys. All fingers lift when it is not.
- The title estimates delay from a key press to the phone's touch service.

## Safety

- USB only: when the cable is out, Tapper stops. It never falls back to Wi-Fi.
- `/Applications/Tapper.app/Contents/MacOS/tapper-helper --wifi-off` turns off the phone's Wi-Fi connections to computers (Finder's "Show this iPhone when on Wi-Fi"). In Xcode, also turn off "Connect via network" for the phone.
- Every finger lifts when Tapper loses focus, when you switch modes, and when it quits.

## Privacy

Tapper processes the connected iPhone's screen frames and Mac input locally. Settings
and profiles live in `~/Library/Application Support/Tapper/`. Review exported
profiles, screenshots and logs before sharing them. Keep iPhone pairing records and
signing files private.

## Test tools

- `touchlab/`: TouchLab, a small iOS test app (A B X Y buttons and a joystick) that reports every touch to the Mac. `tapper-helper --probe` uses it to check taps, holds, multi-touch, drags and latency on the phone's own clock. Build it with your own team: `xcodebuild -project touchlab/TouchLab.xcodeproj -target TouchLab -sdk iphoneos -allowProvisioningUpdates DEVELOPMENT_TEAM=<your team> build`.
- `app/build.sh` runs the local Swift self-test. Run
  `cargo test --locked --release --manifest-path helper/Cargo.toml` for the Rust tests.
  CI also runs a local report-format self-test for the simulator helper.

## License and contributions

[MIT](LICENSE) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)
