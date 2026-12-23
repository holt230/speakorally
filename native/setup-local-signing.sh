#!/bin/bash
set -euo pipefail
umask 077

NATIVE_DIR="$(cd "$(dirname "$0")" && pwd)"
SIGNING_DIR="${SPEAKORALLY_SIGNING_DIR:-$HOME/Library/Application Support/SpeakOrally/DevelopmentSigning}"
SIGNING_KEYCHAIN="${SPEAKORALLY_SIGNING_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
CERTIFICATE="$SIGNING_DIR/certificate.pem"

fingerprint() {
  /usr/bin/openssl x509 -in "$1" -noout -fingerprint -sha1 | /usr/bin/sed 's/^[^=]*=//;s/://g'
}

if [ -f "$CERTIFICATE" ]; then
  IDENTITY="$(fingerprint "$CERTIFICATE")"
  if /usr/bin/security find-identity -p codesigning "$SIGNING_KEYCHAIN" | /usr/bin/grep -Fq "$IDENTITY"; then
    printf 'Existing local signing identity: %s\n' "$IDENTITY"
    exit 0
  fi
  printf 'The saved certificate has no matching private key in the selected keychain. Refusing to replace it.\n' >&2
  exit 1
fi
if [ ! -f "$SIGNING_KEYCHAIN" ]; then
  printf 'Signing keychain does not exist: %s\n' "$SIGNING_KEYCHAIN" >&2
  exit 1
fi

mkdir -p "$SIGNING_DIR"
chmod 700 "$SIGNING_DIR"
TASK_TEMP="$(mktemp -d "$SIGNING_DIR/.setup-XXXXXX")"
cleanup() {
  case "$TASK_TEMP" in
    "$SIGNING_DIR"/.setup-*)
      /bin/rm -f "$TASK_TEMP/private-key.pem" "$TASK_TEMP/certificate.pem" "$TASK_TEMP/identity.p12" "$TASK_TEMP/export-password" "$TASK_TEMP/openssl.log"
      /bin/rmdir "$TASK_TEMP" 2>/dev/null || true
      ;;
  esac
}
trap cleanup EXIT

/usr/bin/openssl req -new -x509 -newkey rsa:3072 -nodes -days 3650 \
  -config "$NATIVE_DIR/Signing/local-codesign.cnf" \
  -keyout "$TASK_TEMP/private-key.pem" -out "$TASK_TEMP/certificate.pem" 2>"$TASK_TEMP/openssl.log"
/usr/bin/openssl rand -hex -out "$TASK_TEMP/export-password" 32
/usr/bin/openssl pkcs12 -export -inkey "$TASK_TEMP/private-key.pem" -in "$TASK_TEMP/certificate.pem" \
  -out "$TASK_TEMP/identity.p12" -passout "file:$TASK_TEMP/export-password"
IFS= read -r EXPORT_PASSWORD < "$TASK_TEMP/export-password"
/usr/bin/security import "$TASK_TEMP/identity.p12" -k "$SIGNING_KEYCHAIN" -P "$EXPORT_PASSWORD" -T /usr/bin/codesign
unset EXPORT_PASSWORD
IDENTITY="$(fingerprint "$TASK_TEMP/certificate.pem")"
if ! /usr/bin/security find-identity -p codesigning "$SIGNING_KEYCHAIN" | /usr/bin/grep -Fq "$IDENTITY"; then
  printf 'The identity import could not be verified.\n' >&2
  exit 1
fi
/bin/cp "$TASK_TEMP/certificate.pem" "$CERTIFICATE"
chmod 600 "$CERTIFICATE"
printf 'Prepared local development signing identity: %s\nPublic certificate: %s\n' "$IDENTITY" "$CERTIFICATE"
