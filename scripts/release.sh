#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

PLIST_PATH="$ROOT_DIR/DeskBridge/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST_PATH")"
DIST_DIR="$ROOT_DIR/dist"
BUILD_DIR="$ROOT_DIR/build/ReleaseArchive"

echo "==> Building DeskBridge v${VERSION} (Release)..."
xcodebuild \
  -project "$ROOT_DIR/DeskBridge.xcodeproj" \
  -scheme DeskBridge \
  -configuration Release \
  -derivedDataPath "$BUILD_DIR" \
  clean build

APP_PATH="$BUILD_DIR/Build/Products/Release/DeskBridge.app"
if [ ! -d "$APP_PATH" ]; then
  echo "Error: DeskBridge.app not found at $APP_PATH"
  exit 1
fi

mkdir -p "$DIST_DIR"

ZIP_NAME="DeskBridge-v${VERSION}.zip"
ZIP_PATH="$DIST_DIR/${ZIP_NAME}"
ZIP_SHA_PATH="${ZIP_PATH}.sha256"

DMG_NAME="DeskBridge-v${VERSION}.dmg"
DMG_PATH="$DIST_DIR/${DMG_NAME}"
DMG_SHA_PATH="${DMG_PATH}.sha256"
DMG_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/deskbridge-dmg.XXXXXX")"
trap 'rm -rf "$DMG_STAGE"' EXIT

rm -f "$ZIP_PATH" "$ZIP_SHA_PATH" "$DMG_PATH" "$DMG_SHA_PATH"

echo "==> Packaging ZIP (for in-app hot-update)..."
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"
(cd "$DIST_DIR" && /usr/bin/shasum -a 256 "$ZIP_NAME" > "${ZIP_NAME}.sha256")

echo "==> Packaging DMG (for drag-and-drop install)..."
/usr/bin/ditto "$APP_PATH" "$DMG_STAGE/DeskBridge.app"
ln -s /Applications "$DMG_STAGE/Applications"
/usr/bin/hdiutil create \
  -volname "DeskBridge" \
  -srcfolder "$DMG_STAGE" \
  -ov \
  -format UDZO \
  "$DMG_PATH"
(cd "$DIST_DIR" && /usr/bin/shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256")

echo "==> Packaged Artifacts:"
ls -lh "$ZIP_PATH" "$ZIP_SHA_PATH" "$DMG_PATH" "$DMG_SHA_PATH"
cat "$ZIP_SHA_PATH" "$DMG_SHA_PATH"
