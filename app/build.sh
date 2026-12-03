#!/bin/sh
# Builds app/Tapper.app with both backends inside it:
#   simhelper      iOS Simulator      from sim/simhelper.m
#   tapper-helper  iPhone over USB    from helper/ (Rust). Skipped with a note when cargo is missing.
# `app/build.sh install` also copies the app to /Applications.
set -e
cd "$(dirname "$0")"
APP=Tapper.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

clang -O2 -fobjc-arc -Wall -framework Foundation -framework CoreMedia -framework CoreVideo -framework IOSurface \
    -framework VideoToolbox ../sim/simhelper.m -o ../sim/simhelper
cp ../sim/simhelper "$APP/Contents/MacOS/"

export PATH="/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:$PATH"
if command -v cargo >/dev/null; then
    cargo build --locked --release --quiet --manifest-path ../helper/Cargo.toml
    cp ../helper/target/release/tapper-helper "$APP/Contents/MacOS/"
else
    echo "note: cargo not found, so iPhone mode is not built (install Rust: brew install rustup)"
fi

swiftc -O -swift-version 5 -target arm64-apple-macos15.0 -o "$APP/Contents/MacOS/Tapper" main.swift Core.swift Video.swift Bench.swift

if [ ! -f Resources/AppIcon.icns ]; then
    T=$(mktemp -d)
    swift icon.swift "$T/AppIcon.iconset" && iconutil -c icns "$T/AppIcon.iconset" -o Resources/AppIcon.icns
    rm -rf "$T"
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp ../LICENSE "$APP/Contents/Resources/LICENSE"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.hemkum.tapper</string>
  <key>CFBundleName</key><string>Tapper</string>
  <key>CFBundleDisplayName</key><string>Tapper</string>
  <key>CFBundleExecutable</key><string>Tapper</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
EOF
codesign --force --deep --sign - "$APP"
"$APP/Contents/MacOS/Tapper" --selftest
echo "built $(pwd)/$APP"

if [ "$1" = "install" ]; then
    rm -rf /Applications/Tapper.app
    ditto "$APP" /Applications/Tapper.app
    echo "installed /Applications/Tapper.app"
fi
