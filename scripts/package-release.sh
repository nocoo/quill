#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

SIGN_IDENTITY="${QUILL_SIGN_IDENTITY:-}"
ARCH="arm64"
OUT_DIR="$PROJECT_DIR/build/dist"

usage() {
  cat <<'EOF'
Usage: ./scripts/package-release.sh --sign <identity> [--out-dir <dir>]

Build, strip, sign, and package arm64 Quill.app into a drag-and-drop DMG, a
metadata-preserving ditto zip, and SHA256SUMS.txt. x86_64/universal builds are
unsupported; never falls back to ad-hoc signing.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sign)
      SIGN_IDENTITY="${2:-}"
      shift 2
      ;;
    --out-dir)
      OUT_DIR="${2:-}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ -z "$SIGN_IDENTITY" || "$SIGN_IDENTITY" == "-" ]]; then
  echo "ERROR: pass a valid --sign <identity> or set QUILL_SIGN_IDENTITY (ad-hoc '-' is forbidden)." >&2
  exit 1
fi

ARCH_FLAGS=(--arch arm64)

VERSION_STR="$(tr -d '[:space:]' < "$PROJECT_DIR/VERSION")"
if [[ ! "$VERSION_STR" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "ERROR: Invalid VERSION '$VERSION_STR'" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d /tmp/quill-release-XXXXXX)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

cd "$PROJECT_DIR"
swift build -c release "${ARCH_FLAGS[@]}" -Xswiftc -Osize -Xlinker -dead_strip --package-path "$PROJECT_DIR"
BIN_DIR="$(swift build -c release "${ARCH_FLAGS[@]}" --package-path "$PROJECT_DIR" --show-bin-path)"

PREBUILT="$TMP_DIR/bins"
mkdir -p "$PREBUILT"
cp "$BIN_DIR/QuillApp" "$BIN_DIR/quill" "$PREBUILT/"
strip "$PREBUILT/QuillApp" "$PREBUILT/quill"

bash "$SCRIPT_DIR/build.sh" --prebuilt-dir "$PREBUILT" --sign "$SIGN_IDENTITY"

APP_BUNDLE="$PROJECT_DIR/build/release/Quill.app"
test "$("$APP_BUNDLE/Contents/MacOS/quill" --version)" = "$VERSION_STR"
APP_ARCHS="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/QuillApp")"
CLI_ARCHS="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/quill")"
if [[ "$APP_ARCHS" != "arm64" || "$CLI_ARCHS" != "arm64" ]]; then
  echo "ERROR: Expected arm64-only binaries (got QuillApp='$APP_ARCHS', quill='$CLI_ARCHS')" >&2
  exit 1
fi
codesign --verify --deep --strict "$APP_BUNDLE"

BUNDLE_BYTES="$(find "$APP_BUNDLE" -type f -exec stat -f%z {} + | awk '{sum+=$1} END {print sum+0}')"
if [[ "$BUNDLE_BYTES" -ge 20000000 ]]; then
  echo "ERROR: Quill.app exceeds 20 MB cap (${BUNDLE_BYTES} bytes)" >&2
  exit 1
fi

STAGING="$TMP_DIR/dmg"
mkdir -p "$STAGING" "$OUT_DIR"
ditto "$APP_BUNDLE" "$STAGING/Quill.app"
ln -s /Applications "$STAGING/Applications"

cat > "$STAGING/README.txt" <<EOF
Quill v${VERSION_STR} (${ARCH}, Apple Silicon, macOS 14.0+)
==================================================

中文安装说明
------------
1. 将 Quill.app 拖入 Applications（应用程序）目录。
2. 本安装包未使用 Apple Developer ID 公证；首次打开若提示无法验证或已损坏，请在终端执行：

   xattr -dr com.apple.quarantine /Applications/Quill.app && open /Applications/Quill.app

3. 打开 Quill，按引导授予「麦克风」与「辅助功能」权限。
4. 在设置页「云端与模型」填入 Larky API Key（写入 0600 权限的 ~/.config/larky/keys/quill.env），如需批处理精校与自动热词，请确保本机 Magpie 网关运行于 http://127.0.0.1:3425/v1。
5. 内置 CLI 路径：/Applications/Quill.app/Contents/MacOS/quill

English Install Notes
---------------------
1. Drag Quill.app into Applications.
2. This release is not notarized with a Developer ID certificate. If macOS Gatekeeper blocks launch, run:

   xattr -dr com.apple.quarantine /Applications/Quill.app && open /Applications/Quill.app

3. Open Quill and grant Microphone and Accessibility permissions.
4. Configure your Larky API key in Settings (stored in 0600 ~/.config/larky/keys/quill.env). Optional local refinement and hotword extraction use Magpie at http://127.0.0.1:3425/v1.
5. Bundled CLI path: /Applications/Quill.app/Contents/MacOS/quill
EOF

BASE_NAME="Quill-v${VERSION_STR}-macos-${ARCH}"
DMG_PATH="$OUT_DIR/${BASE_NAME}.dmg"
ZIP_PATH="$OUT_DIR/${BASE_NAME}.zip"
SUMS_PATH="$OUT_DIR/SHA256SUMS.txt"

rm -f "$OUT_DIR/Quill-v${VERSION_STR}-macos-"*.dmg "$OUT_DIR/Quill-v${VERSION_STR}-macos-"*.zip "$SUMS_PATH"
hdiutil create -volname "Quill ${VERSION_STR}" -srcfolder "$STAGING" -ov -format UDZO -imagekey zlib-level=9 "$DMG_PATH" >/dev/null
if ! codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG_PATH" 2>/dev/null; then
  codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$DMG_PATH"
fi
codesign --verify "$DMG_PATH"

ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
(cd "$OUT_DIR" && shasum -a 256 "${BASE_NAME}.dmg" "${BASE_NAME}.zip" > SHA256SUMS.txt)

echo "Packaged release assets in $OUT_DIR:"
echo "  - $DMG_PATH"
echo "  - $ZIP_PATH"
echo "  - $SUMS_PATH"
echo "Quill.app size: ${BUNDLE_BYTES} bytes (${APP_ARCHS})"
