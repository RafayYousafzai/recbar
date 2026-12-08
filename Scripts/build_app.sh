#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$PROJECT_DIR/build"
APP_BUNDLE="$BUILD_DIR/RecBar.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Building RecBar (release)..."
cd "$PROJECT_DIR"
swift build -c release --disable-sandbox

BIN_PATH="$(swift build -c release --show-bin-path)/RecBar"

echo "==> Assembling RecBar.app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/RecBar"
chmod +x "$MACOS_DIR/RecBar"
cp "$PROJECT_DIR/Info.plist" "$CONTENTS_DIR/Info.plist"
printf "APPL????" > "$CONTENTS_DIR/PkgInfo"

# Generate the AppIcon.icns, drawn in code
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

swift "$PROJECT_DIR/Scripts/generate_icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
rm -rf "$ICONSET_DIR"

echo "==> Signing RecBar.app..."
# A fixed identifier keeps the ad-hoc signature's identity stable between builds,
# which helps macOS keep the Screen Recording / Microphone / Camera grants.
codesign --force --deep --sign - --identifier com.rafay.recbar "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Built successfully at: $APP_BUNDLE"
