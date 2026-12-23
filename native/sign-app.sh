#!/bin/bash
set -euo pipefail

NATIVE_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="${1:?Pass the saved SpeakOrally.app path}"
SIGNING_DIR="${SPEAKORALLY_SIGNING_DIR:-$HOME/Library/Application Support/SpeakOrally/DevelopmentSigning}"
SIGNING_KEYCHAIN="${SPEAKORALLY_SIGNING_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
CERTIFICATE="$SIGNING_DIR/certificate.pem"
IDENTITY_FILE="$SIGNING_DIR/identity.sha1"
SELECTED_IDENTITY="${SPEAKORALLY_SIGNING_IDENTITY:-}"
SIGNING_OPTIONS=(--identifier com.speakorally.desktop)
if [ "${SPEAKORALLY_HARDENED_RUNTIME:-0}" = 1 ]; then
  SIGNING_OPTIONS+=(--options runtime --entitlements "$NATIVE_DIR/Signing/App.entitlements")
fi

if [ -z "$SELECTED_IDENTITY" ] && [ -f "$IDENTITY_FILE" ]; then
  SELECTED_IDENTITY="$(/bin/cat "$IDENTITY_FILE")"
  if ! [[ "$SELECTED_IDENTITY" =~ ^[A-Fa-f0-9]{40}$ ]]; then
    printf 'Invalid saved signing identity; refusing to change application identity.\n' >&2
    exit 1
  fi
fi

if [ ! -f "$APP_DIR/Contents/MacOS/SpeakOrally" ] || \
   [ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$APP_DIR/Contents/Info.plist")" != com.speakorally.desktop ]; then
  printf 'Refusing to sign an unexpected application: %s\n' "$APP_DIR" >&2
  exit 1
fi

if [ -n "$SELECTED_IDENTITY" ]; then
  /usr/bin/codesign --force --sign "$SELECTED_IDENTITY" --keychain "$SIGNING_KEYCHAIN" \
    --timestamp=none "${SIGNING_OPTIONS[@]}" "$APP_DIR"
elif [ -f "$CERTIFICATE" ]; then
  IDENTITY="$(/usr/bin/openssl x509 -in "$CERTIFICATE" -noout -fingerprint -sha1 | /usr/bin/sed 's/^[^=]*=//;s/://g')"
  if ! [[ "$IDENTITY" =~ ^[A-Fa-f0-9]{40}$ ]]; then
    printf 'Invalid signing certificate fingerprint.\n' >&2
    exit 1
  fi
  REQUIREMENT="designated => identifier \"com.speakorally.desktop\" and certificate leaf = H\"$IDENTITY\""
  /usr/bin/codesign --force --sign "$IDENTITY" --keychain "$SIGNING_KEYCHAIN" --timestamp=none \
    "${SIGNING_OPTIONS[@]}" --requirements "=$REQUIREMENT" "$APP_DIR"
elif [ "${SPEAKORALLY_ALLOW_ADHOC:-0}" = 1 ]; then
  printf 'Using explicitly requested ad-hoc signing; this build will not preserve system permissions across code changes.\n' >&2
  /usr/bin/codesign --force --sign - "${SIGNING_OPTIONS[@]}" "$APP_DIR"
else
  printf 'Stable signing is not configured. Run native/setup-local-signing.sh or set SPEAKORALLY_SIGNING_IDENTITY.\n' >&2
  exit 1
fi

/usr/bin/codesign --verify --deep --strict "$APP_DIR"
/usr/bin/codesign -d -r- "$APP_DIR"
