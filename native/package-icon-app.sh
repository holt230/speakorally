#!/bin/bash
set -euo pipefail

NATIVE_DIR="$(cd "$(dirname "$0")" && pwd)"
SOURCE_APP="$NATIVE_DIR/build-system/SpeakOrally.app"
OUTPUT_ROOT="${SPEAKORALLY_PACKAGE_ROOT:-$NATIVE_DIR/build-icon}"
OUTPUT_APP="$OUTPUT_ROOT/SpeakOrally.app"
EXECUTABLE="$SOURCE_APP/Contents/MacOS/SpeakOrally"

if [ ! -f "$EXECUTABLE" ] || [ ! -f "$NATIVE_DIR/Assets/AppIcon.icns" ]; then
  printf 'Missing source application or icon resource.\n' >&2
  exit 1
fi
if [ -e "$OUTPUT_APP" ]; then
  printf 'Refusing to overwrite existing app: %s\n' "$OUTPUT_APP" >&2
  exit 1
fi
for source in "$NATIVE_DIR"/Sources/*.swift; do
  if [ "$source" -nt "$EXECUTABLE" ]; then
    printf 'Source is newer than the application; rebuild before packaging: %s\n' "$source" >&2
    exit 1
  fi
done

mkdir -p "$OUTPUT_ROOT"
cp -R "$SOURCE_APP" "$OUTPUT_APP"
mkdir -p "$OUTPUT_APP/Contents/Resources"
cp "$NATIVE_DIR/Info.plist" "$OUTPUT_APP/Contents/Info.plist"
cp "$NATIVE_DIR/Assets/AppIcon.icns" "$OUTPUT_APP/Contents/Resources/AppIcon.icns"
/bin/bash "$NATIVE_DIR/sign-app.sh" "$OUTPUT_APP"
printf 'Packaged without recompiling: %s\n' "$OUTPUT_APP"
