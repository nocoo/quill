#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

PREBUILT_DIR=""
SIGN_IDENTITY=""
NO_SIGN=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --prebuilt-dir)
            PREBUILT_DIR="$2"
            shift 2
            ;;
        --sign)
            SIGN_IDENTITY="$2"
            shift 2
            ;;
        --no-sign)
            NO_SIGN=1
            shift
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

BUILD_DIR="$PROJECT_DIR/build"
RELEASE_DIR="$BUILD_DIR/release"
APP_BUNDLE="$RELEASE_DIR/Quill.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

if [[ -n "$PREBUILT_DIR" ]]; then
    BIN_DIR="$PREBUILT_DIR"
else
    swift build -c release -Xswiftc -Osize -Xlinker -dead_strip --package-path "$PROJECT_DIR"
    BIN_DIR="$(swift build -c release --package-path "$PROJECT_DIR" --show-bin-path)"
fi

APP_BIN="$BIN_DIR/QuillApp"
CLI_BIN="$BIN_DIR/quill"

test -f "$APP_BIN" || { echo "ERROR: Missing QuillApp at $APP_BIN" >&2; exit 1; }
test -f "$CLI_BIN" || { echo "ERROR: Missing quill at $CLI_BIN" >&2; exit 1; }

cp "$APP_BIN" "$MACOS_DIR/QuillApp"
cp "$CLI_BIN" "$MACOS_DIR/quill"
chmod +x "$MACOS_DIR/QuillApp" "$MACOS_DIR/quill"

if [[ -z "$PREBUILT_DIR" ]]; then
    strip -x "$MACOS_DIR/QuillApp" "$MACOS_DIR/quill"
fi

ICONSET_TMP="$(mktemp -d /tmp/quill-iconset-XXXXXX)"
ICONSET_DIR="${ICONSET_TMP}/AppIcon.iconset"
trap 'rm -rf "$ICONSET_TMP"' EXIT
swift "$SCRIPT_DIR/make-icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
cp "$PROJECT_DIR/Sources/QuillApp/Resources/brand/"*.png "$RESOURCES_DIR/"
cp "$PROJECT_DIR/Sources/QuillApp/Resources/sounds/"*.wav "$RESOURCES_DIR/"

VERSION_STR="$("$MACOS_DIR/quill" --version)"
cp "$PROJECT_DIR/Sources/QuillApp/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION_STR}" "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${VERSION_STR}" "$CONTENTS_DIR/Info.plist"

plutil -lint "$CONTENTS_DIR/Info.plist" >/dev/null
MIC_DESC="$(/usr/libexec/PlistBuddy -c 'Print :NSMicrophoneUsageDescription' "$CONTENTS_DIR/Info.plist")"
if [[ -z "$MIC_DESC" ]]; then
    echo "ERROR: NSMicrophoneUsageDescription must be non-empty" >&2
    exit 1
fi

if [[ "$NO_SIGN" -eq 0 ]]; then
    if [[ -z "$SIGN_IDENTITY" ]]; then
        MATCHES="$(security find-identity -v -p codesigning | grep -E '"Apple Development:.*93WWLTN9XU|"Apple Development:' || true)"
        MATCH_COUNT="$(printf '%s\n' "$MATCHES" | sed '/^$/d' | wc -l | tr -d ' ')"
        if [[ "$MATCH_COUNT" -ne 1 ]]; then
            echo "ERROR: Specify --sign \"<identity>\" (found ${MATCH_COUNT} candidate identities)" >&2
            exit 1
        fi
        SIGN_IDENTITY="$(printf '%s\n' "$MATCHES" | sed -E 's/^[[:space:]]*[0-9]+\) ([0-9A-F]{40}).*/\1/')"
    fi
    ENTITLEMENTS="$PROJECT_DIR/Sources/QuillApp/Resources/QuillApp.entitlements"
    TIMESTAMP_FLAG="--timestamp"
    if ! codesign --force --options runtime \
        --sign "$SIGN_IDENTITY" \
        --identifier "com.nocoo.quill.cli" \
        "$TIMESTAMP_FLAG" \
        "$MACOS_DIR/quill" 2>/dev/null; then
        TIMESTAMP_FLAG="--timestamp=none"
        codesign --force --options runtime \
            --sign "$SIGN_IDENTITY" \
            --identifier "com.nocoo.quill.cli" \
            "$TIMESTAMP_FLAG" \
            "$MACOS_DIR/quill"
    fi
    codesign --force --options runtime \
        --sign "$SIGN_IDENTITY" \
        --identifier "com.nocoo.quill" \
        --entitlements "$ENTITLEMENTS" \
        "$TIMESTAMP_FLAG" \
        "$APP_BUNDLE"
    codesign --verify --deep --strict "$APP_BUNDLE"
fi

echo "Built $APP_BUNDLE (QuillApp + quill, v${VERSION_STR})"
