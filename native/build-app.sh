#!/bin/bash
set -euo pipefail

NATIVE_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_ROOT="${SPEAKORALLY_BUILD_ROOT:-$NATIVE_DIR/build}"
APP_DIR="$BUILD_ROOT/SpeakOrally.app"
ARCH="$(uname -m)"
CONFIGURATION="${SPEAKORALLY_CONFIGURATION:-debug}"
case "$CONFIGURATION" in
  debug) SWIFT_OPTIONS=(-Onone -D SPEAKORALLY_DEVELOPMENT) ;;
  release) SWIFT_OPTIONS=(-O) ;;
  *) printf 'Unknown build configuration: %s\n' "$CONFIGURATION" >&2; exit 1 ;;
esac
SOURCES=()
for source in "$NATIVE_DIR"/Sources/*.swift; do
  if [ "$CONFIGURATION" = release ] && [ "$(basename "$source")" = SelfTests.swift ]; then
    continue
  fi
  SOURCES+=("$source")
done

mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$NATIVE_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$NATIVE_DIR/Assets/AppIconV2.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
/usr/bin/plutil -insert SpeakOrallyBuildConfiguration -string "$CONFIGURATION" "$APP_DIR/Contents/Info.plist"
/usr/bin/xcrun swiftc -swift-version 5 -parse-as-library -j 1 \
  "${SWIFT_OPTIONS[@]}" \
  -target "${ARCH}-apple-macos13.0" \
  -framework SwiftUI -framework AppKit -framework AVFoundation -framework Security -framework LocalAuthentication -framework Speech -framework Carbon -framework ApplicationServices \
  "${SOURCES[@]}" \
  -o "$APP_DIR/Contents/MacOS/SpeakOrally"
if [ "$CONFIGURATION" = release ]; then
  /usr/bin/strip -x "$APP_DIR/Contents/MacOS/SpeakOrally"
  SPEAKORALLY_HARDENED_RUNTIME=1 /bin/bash "$NATIVE_DIR/sign-app.sh" "$APP_DIR"
else
  /bin/bash "$NATIVE_DIR/sign-app.sh" "$APP_DIR"
fi
printf 'Built: %s\n' "$APP_DIR"
