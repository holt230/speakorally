#!/bin/bash
set -euo pipefail

NATIVE_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="${1:-$NATIVE_DIR/build-release/SpeakOrally.app}"
INFO="$APP_DIR/Contents/Info.plist"
EXECUTABLE="$APP_DIR/Contents/MacOS/SpeakOrally"

if [ ! -f "$EXECUTABLE" ] || \
   [ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$INFO")" != com.speakorally.desktop ] || \
   [ "$(/usr/bin/plutil -extract SpeakOrallyBuildConfiguration raw "$INFO")" != release ]; then
  printf 'Pass a signed Release build of SpeakOrally.app.\n' >&2
  exit 1
fi
if [ ! -x "$EXECUTABLE" ]; then
  printf 'The application executable has no execute permission; refusing to package it.\n' >&2
  exit 1
fi
/usr/bin/codesign --verify --deep --strict "$APP_DIR"
SIGNATURE="$(/usr/bin/codesign -d --verbose=4 "$APP_DIR" 2>&1)"
if [[ "$SIGNATURE" == *'Signature=adhoc'* ]] || [[ "$SIGNATURE" != *'(runtime)'* ]]; then
  printf 'Release packaging requires stable signing and Hardened Runtime.\n' >&2
  exit 1
fi
VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$INFO")"
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  printf 'Invalid release version.\n' >&2
  exit 1
fi
ARCH="$(/usr/bin/lipo -archs "$EXECUTABLE")"
case "$ARCH" in
  arm64|x86_64) ;;
  'x86_64 arm64'|'arm64 x86_64') ARCH=universal ;;
  *) printf 'Unsupported release architecture: %s\n' "$ARCH" >&2; exit 1 ;;
esac
OUTPUT_ROOT="${SPEAKORALLY_RELEASE_ROOT:-$NATIVE_DIR/../output/releases/$VERSION}"
PACKAGE_FORMAT="${SPEAKORALLY_PACKAGE_FORMAT:-dmg}"
case "$PACKAGE_FORMAT" in
  dmg|zip) ;;
  *) printf 'Unsupported package format: %s\n' "$PACKAGE_FORMAT" >&2; exit 1 ;;
esac
ARCHIVE_NAME="随言-${VERSION}-macOS-${ARCH}.${PACKAGE_FORMAT}"
ARCHIVE="$OUTPUT_ROOT/$ARCHIVE_NAME"
if [ -e "$ARCHIVE" ] || [ -e "$ARCHIVE.sha256" ]; then
  printf 'Refusing to overwrite existing release: %s\n' "$ARCHIVE" >&2
  exit 1
fi
mkdir -p "$OUTPUT_ROOT"
STAGING_DIR="$(mktemp -d "$OUTPUT_ROOT/.packaging-XXXXXX")"
cleanup() {
  case "$STAGING_DIR" in
    "$OUTPUT_ROOT"/.packaging-*) /bin/rm -rf -- "$STAGING_DIR" ;;
  esac
}
trap cleanup EXIT
mkdir -p "$STAGING_DIR/payload"
STAGED_APP="$STAGING_DIR/payload/SpeakOrally.app"
/usr/bin/ditto "$APP_DIR" "$STAGED_APP"
/bin/chmod 755 "$STAGED_APP/Contents/MacOS/SpeakOrally"
/usr/bin/codesign --verify --deep --strict "$STAGED_APP"
cat > "$STAGING_DIR/使用说明.txt" <<EOF
随言 ${VERSION}
适用于 macOS 13 或更新版本。本包架构：${ARCH}。

安装与更新
打开 DMG 后，将 SpeakOrally.app 拖入 Applications，再从应用程序中启动。
如使用 ZIP，请在 Mac 上用系统归档实用工具解压；应用内文件需保留执行权限。
更新前从菜单栏退出随言，再替换同一路径的 App。服务配置和密钥会保留在本机。

开始听写
首次打开时，根据权限页指引开启所需权限，验证通过后进入随言。
将光标放在输入框，按一次快捷键开始说话，再按一次结束。
可在设置中自定义快捷键。默认快捷键为 Option + Space。
自动填入后请核对文字，再自行发送。

语音服务
可以使用系统识别或云端语音识别，两种方式都会经过文字整理。
在设置中为语音和整理服务分别配置地址、模型与密钥，整理规则可自行编辑。
服务密钥保存在 macOS 钥匙串。
EOF
if [ "$PACKAGE_FORMAT" = dmg ]; then
  /bin/ln -s /Applications "$STAGING_DIR/payload/Applications"
  /bin/cp "$STAGING_DIR/使用说明.txt" "$STAGING_DIR/payload/使用说明.txt"
  /usr/bin/hdiutil create -srcfolder "$STAGING_DIR/payload" -volname "随言" \
    -fs HFS+ -format UDZO -quiet "$STAGING_DIR/$ARCHIVE_NAME"
  /usr/bin/hdiutil verify -quiet "$STAGING_DIR/$ARCHIVE_NAME"
else
  /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$STAGED_APP" "$STAGING_DIR/$ARCHIVE_NAME"
fi
(
  cd "$STAGING_DIR"
  /usr/bin/shasum -a 256 "$ARCHIVE_NAME" > "$ARCHIVE_NAME.sha256"
)
/bin/mv "$STAGING_DIR/$ARCHIVE_NAME" "$ARCHIVE"
/bin/mv "$STAGING_DIR/$ARCHIVE_NAME.sha256" "$ARCHIVE.sha256"
/bin/cp "$STAGING_DIR/使用说明.txt" "$OUTPUT_ROOT/使用说明.txt"
printf 'Packaged: %s\nChecksum: %s.sha256\n' "$ARCHIVE" "$ARCHIVE"
