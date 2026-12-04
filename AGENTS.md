# Working on Tapper

Tapper is an experimental macOS AppKit app. The Rust helper handles the USB path
and the Objective-C helper handles the iOS Simulator. TouchLab is a separate
device test app.

## Testing

- Run `app/build.sh` for the macOS bundle and its local Swift self-test.
- Run `cargo test --locked --release --manifest-path helper/Cargo.toml` for the
  Rust helper tests. Keep the lockfile committed.
- The macOS workflow also builds and runs the simulator helper with `-DSELFTEST`.
  It tests report bytes in memory. These checks require no attached iPhone or simulator.
- Leave install, device, simulator, probe and bench runs to explicitly requested
  integration testing. Label existing device measurements with the tested setup.

## Local data

Keep chats, pairing records, provisioning profiles, keys, device IDs, personal
layouts and screen recordings out of Git. Put local work in ignored `local/`.
Review any profile, screenshot or log before publishing it.

## Public baseline

Start public work from current `main` in [hemkum/iphone-tapper](https://github.com/hemkum/iphone-tapper).
Port reviewed changes from older copies onto that baseline. Keep private development
history and personal layouts out of the public repository.
