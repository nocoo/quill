#!/bin/bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:${PATH:-}"

ZERO_OID="0000000000000000000000000000000000000000"
repo="$(git rev-parse --show-toplevel)"

oids=()
seen_commits=" "
while read -r _local_ref local_oid _remote_ref _remote_oid; do
    if [ -z "${local_oid:-}" ] || [ "$local_oid" = "$ZERO_OID" ]; then
        continue
    fi
    commit_oid="$(git -C "$repo" rev-parse "${local_oid}^{commit}")"
    case "$seen_commits" in
        *" $commit_oid "*)
            echo "Pre-push: skipping duplicate commit $commit_oid (already queued in this push)."
            continue
            ;;
    esac
    seen_commits="${seen_commits}${commit_oid} "
    oids+=("$commit_oid")
done

if [ ${#oids[@]} -eq 0 ]; then
    echo "Pre-push: delete-only push, skipping."
    exit 0
fi

snapshot=""
cleanup() {
    if [ -n "${snapshot:-}" ]; then
        rm -rf "$snapshot"
        snapshot=""
    fi
}
trap cleanup EXIT

for oid in "${oids[@]}"; do
    echo "=== Pre-push: commit $oid ==="
    snapshot="$(mktemp -d /tmp/quill-push-XXXXXX)"
    git -C "$repo" archive "$oid" | tar -x -C "$snapshot"

    pushd "$snapshot" >/dev/null
    echo "[G1] gitleaks dir scan"
    gitleaks dir . --no-banner --redact

    echo "[B1] release build + strip + size check"
    swift build -c release -Xswiftc -Osize -Xlinker -dead_strip
    BIN_DIR="$(swift build -c release --show-bin-path)"
    mkdir -p b1-bins
    cp "${BIN_DIR}/QuillApp" b1-bins/QuillApp
    cp "${BIN_DIR}/quill" b1-bins/quill
    strip b1-bins/QuillApp b1-bins/quill
    chmod +x b1-bins/QuillApp b1-bins/quill
    app_size="$(stat -f%z b1-bins/QuillApp)"
    test "$app_size" -lt 20000000

    echo "[L3] integration tests"
    QUILL_TEST_MODE=1 swift test --filter QuillIntegrationTests

    echo "[L4] black-box E2E against B1 binary"
    QUILL_TEST_MODE=1 bash "$snapshot/scripts/test-e2e.sh" "${snapshot}/b1-bins/quill"

    echo "[P1] package Quill.app + plist + arch + size check"
    bash "$snapshot/scripts/build.sh" --prebuilt-dir "${snapshot}/b1-bins" --no-sign
    APP="build/release/Quill.app"
    PLIST="${APP}/Contents/Info.plist"
    plutil -lint "$PLIST"
    test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$PLIST")" = "QuillApp"
    test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")" = "com.nocoo.quill"
    test "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")" = "14.0"
    test -n "$(/usr/libexec/PlistBuddy -c 'Print :NSMicrophoneUsageDescription' "$PLIST")"
    test "$(lipo -archs "${APP}/Contents/MacOS/QuillApp")" = "arm64"
    test "$(lipo -archs "${APP}/Contents/MacOS/quill")" = "arm64"
    bundle_bytes="$(find "$APP" -type f -exec stat -f%z {} + | awk '{sum+=$1} END {print sum+0}')"
    test "$bundle_bytes" -lt 20000000
    QUILL_TEST_MODE=1 "${APP}/Contents/MacOS/quill" --version >/dev/null
    popd >/dev/null
    cleanup
done

echo "Pre-push passed: B1 L3 L4 P1 G1"
