#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

PLIST_PATH="$ROOT_DIR/DeskBridge/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST_PATH")"
DIST_DIR="$ROOT_DIR/dist"
BUILD_DIR="$ROOT_DIR/build/ReleaseArchive"

APP_PATH="$BUILD_DIR/Build/Products/Release/DeskBridge.app"

CLT_WORK=""
DMG_STAGE=""
cleanup() {
  [ -n "$CLT_WORK" ] && rm -rf "$CLT_WORK"
  [ -n "$DMG_STAGE" ] && rm -rf "$DMG_STAGE"
}
trap cleanup EXIT

echo "==> Building DeskBridge v${VERSION} (Release)..."
if xcodebuild -version >/dev/null 2>&1; then
  xcodebuild \
    -project "$ROOT_DIR/DeskBridge.xcodeproj" \
    -scheme DeskBridge \
    -configuration Release \
    -derivedDataPath "$BUILD_DIR" \
    clean build
else
  echo "    (Xcode unavailable, falling back to CommandLineTools universal swiftc build)"
  CLT_WORK="$(mktemp -d "${TMPDIR:-/tmp}/deskbridge-clt.XXXXXX")"
  rm -rf "$APP_PATH"
  mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"

  SWIFT_FILES=("${(@f)$(find "$ROOT_DIR/DeskBridge" -type f -name '*.swift' | sort)}")
  if [ "${#SWIFT_FILES[@]}" -eq 0 ]; then
    echo "Error: No Swift source files found under $ROOT_DIR/DeskBridge"
    exit 1
  fi

  for ARCH in x86_64 arm64; do
    echo "    Compiling ${ARCH}..."
    xcrun swiftc -swift-version 5 -O -parse-as-library \
      -target "${ARCH}-apple-macosx15.0" \
      -module-cache-path "$CLT_WORK/module-cache-${ARCH}" \
      -o "$CLT_WORK/DeskBridge-${ARCH}" \
      "${SWIFT_FILES[@]}"
  done

  xcrun lipo -create "$CLT_WORK/DeskBridge-x86_64" "$CLT_WORK/DeskBridge-arm64" -output "$APP_PATH/Contents/MacOS/DeskBridge"
  xcrun lipo "$APP_PATH/Contents/MacOS/DeskBridge" -verify_arch x86_64 arm64

  HELPER_SRC="$ROOT_DIR/DeskBridge/Helper/DeskBridgeFanHelper.c"
  if [ -f "$HELPER_SRC" ]; then
    echo "    Compiling DeskBridgeFanHelper (universal)..."
    mkdir -p "$APP_PATH/Contents/Helpers"
    for ARCH in x86_64 arm64; do
      xcrun clang -std=c11 -O2 -target "${ARCH}-apple-macosx15.0" \
        -framework IOKit -framework CoreFoundation \
        -o "$CLT_WORK/DeskBridgeFanHelper-${ARCH}" \
        "$HELPER_SRC"
    done
    xcrun lipo -create "$CLT_WORK/DeskBridgeFanHelper-x86_64" "$CLT_WORK/DeskBridgeFanHelper-arm64" \
      -output "$APP_PATH/Contents/Helpers/DeskBridgeFanHelper"
    chmod 755 "$APP_PATH/Contents/Helpers/DeskBridgeFanHelper"
  fi

  cp "$PLIST_PATH" "$APP_PATH/Contents/Info.plist"
  PLIST_BIN="/usr/libexec/PlistBuddy"
  "$PLIST_BIN" -c 'Set :CFBundleIdentifier com.songh.deskbridge' "$APP_PATH/Contents/Info.plist"
  "$PLIST_BIN" -c 'Set :CFBundleExecutable DeskBridge' "$APP_PATH/Contents/Info.plist"
  "$PLIST_BIN" -c 'Set :LSMinimumSystemVersion 15.0' "$APP_PATH/Contents/Info.plist"
  "$PLIST_BIN" -c 'Delete :CFBundleIconFile' "$APP_PATH/Contents/Info.plist" >/dev/null 2>&1 || true
  "$PLIST_BIN" -c 'Add :CFBundleIconFile string AppIcon' "$APP_PATH/Contents/Info.plist"

  ICONS_DIR="$ROOT_DIR/DeskBridge/Assets.xcassets/AppIcon.appiconset"
  python3 - "$ICONS_DIR" "$APP_PATH/Contents/Resources/AppIcon.icns" <<'PY'
import pathlib
import struct
import sys

icons = pathlib.Path(sys.argv[1])
chunks = []
for kind, size in ((b'icp4', 16), (b'icp5', 32), (b'icp6', 64),
                   (b'ic07', 128), (b'ic08', 256), (b'ic09', 512), (b'ic10', 1024)):
    data = (icons / f'icon-{size}.png').read_bytes()
    chunks.append(kind + struct.pack('>I', len(data) + 8) + data)
content = b''.join(chunks)
pathlib.Path(sys.argv[2]).write_bytes(b'icns' + struct.pack('>I', len(content) + 8) + content)
PY

  resolve_signing_identity() {
    if [ -n "${DESKBRIDGE_CODESIGN_IDENTITY:-}" ]; then
      printf '%s\n' "$DESKBRIDGE_CODESIGN_IDENTITY"
      return
    fi
    local identities=""
    local matched=""
    identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    for candidate in "DeskBridge Local Signing" "Developer ID Application" "Apple Development"; do
      matched="$(printf '%s\n' "$identities" | grep -F "$candidate" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
      if [ -n "$matched" ]; then
        printf '%s\n' "$matched"
        return
      fi
    done
    printf '%s\n' "-"
  }

  SIGN_IDENTITY="$(resolve_signing_identity)"
  if [ "$SIGN_IDENTITY" = "-" ]; then
    echo "    [提示] 当前未发现持久代码签名证书，回退为临时 Ad-hoc 签名 (-)。"
    echo "           每次重编会变更 CDHash 导致辅助功能需重新勾选；可在「钥匙串访问」创建名为 \"DeskBridge Local Signing\" 的代码签名证书或设置 DESKBRIDGE_CODESIGN_IDENTITY。"
    codesign --force --sign - "$APP_PATH"
  elif [[ "$SIGN_IDENTITY" == Developer\ ID\ Application* ]]; then
    echo "    使用持久代码签名证书 (Hardened Runtime): $SIGN_IDENTITY"
    codesign --force --deep --options runtime --sign "$SIGN_IDENTITY" "$APP_PATH"
  else
    echo "    使用持久代码签名证书: $SIGN_IDENTITY"
    codesign --force --deep --timestamp=none --sign "$SIGN_IDENTITY" "$APP_PATH"
  fi
  codesign --verify --deep --strict "$APP_PATH"
fi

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
