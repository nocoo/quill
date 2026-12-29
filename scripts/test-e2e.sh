#!/bin/bash
set -euo pipefail

QUILL_BIN="${1:-}"
if [ -z "$QUILL_BIN" ] || [ ! -x "$QUILL_BIN" ]; then
    echo "Usage: test-e2e.sh <path-to-quill-binary>" >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSION_FILE="${SCRIPT_DIR}/../VERSION"
test -f "$VERSION_FILE" || { echo "Missing VERSION file at $VERSION_FILE" >&2; exit 1; }
EXPECTED_VERSION="$(tr -d '[:space:]' < "$VERSION_FILE")"
test -n "$EXPECTED_VERSION"

TMP_CFG="$(mktemp -d /tmp/quill-e2e-XXXXXX)"
cleanup() { rm -rf "$TMP_CFG"; }
trap cleanup EXIT

run_isolated() {
    env -i PATH="/usr/bin:/bin:/usr/sbin:/sbin" HOME="$TMP_CFG" \
        QUILL_TEST_MODE=1 QUILL_CONFIG_DIR="$TMP_CFG/cfg" \
        "$QUILL_BIN" "$@"
}

ver_out="$(run_isolated --version)"
test "$ver_out" = "$EXPECTED_VERSION"

skill_out="$(run_isolated --skill)"
grep -q "quill doctor" <<< "$skill_out"
grep -q "quill logs" <<< "$skill_out"

show_json="$(run_isolated config show --json)"
printf '%s' "$show_json" | jq -e '.ok == true and .command == "config" and .data.speechProvider == "mai"' >/dev/null

set_google="$(run_isolated config set speechProvider google --json)"
printf '%s' "$set_google" | jq -e '.ok == true and .data.speechProvider == "google"' >/dev/null
printf '%s' "$(run_isolated config show --json)" | jq -e '.data.speechProvider == "google"' >/dev/null

set +e
run_isolated config set speechProvider invalid_provider >/dev/null 2>&1
rc_bad_provider=$?
google_probe_json="$(run_isolated probe --json 2>&1)"
rc_google_probe=$?
set -e
test "$rc_bad_provider" -eq 1
test "$rc_google_probe" -eq 2
printf '%s' "$google_probe_json" | jq -e '.ok == false and .command == "probe" and .data.provider == "google" and .data.batch.status == "skipped" and .data.fastLlm.status == "skipped" and (.data.userGuidance | length > 0)' >/dev/null

run_isolated config set speechProvider mai --json >/dev/null

set_json="$(run_isolated config set historyLimit 25 --json)"
printf '%s' "$set_json" | jq -e '.ok == true and .data.historyLimit == 25' >/dev/null

show_after="$(run_isolated config show --json)"
printf '%s' "$show_after" | jq -e '.data.historyLimit == 25' >/dev/null

doctor_json="$(run_isolated doctor --json)"
printf '%s' "$doctor_json" | jq -e '.ok == true and .command == "doctor" and .data.tccSubject == "host-terminal"' >/dev/null

set +e
run_isolated unknown-cmd >/dev/null 2>&1
rc_usage=$?
run_isolated config set unknownKey 1 >/dev/null 2>&1
rc_bad_key=$?
printf '{broken-json' > "$TMP_CFG/cfg/config.json"
chmod 600 "$TMP_CFG/cfg/config.json"
run_isolated config show --json >/dev/null 2>&1
rc_corrupt_recover=$?
set -e

test "$rc_usage" -eq 1
test "$rc_bad_key" -eq 1
test "$rc_corrupt_recover" -eq 0

ls "$TMP_CFG/cfg"/config.corrupt-*.json >/dev/null 2>&1

set +e
run_isolated config set historyLimit -5 >/dev/null 2>&1
rc_bad_val=$?
set -e
test "$rc_bad_val" -eq 1

mv "$TMP_CFG/cfg/quill.lock" "$TMP_CFG/cfg/quill.lock.bak"
mkdir "$TMP_CFG/cfg/quill.lock"
set +e
run_isolated config set historyLimit 10 --json >/dev/null 2>&1
rc_io=$?
set -e
rmdir "$TMP_CFG/cfg/quill.lock"
mv "$TMP_CFG/cfg/quill.lock.bak" "$TMP_CFG/cfg/quill.lock"
test "$rc_io" -eq 4

set +e
probe_json="$(run_isolated probe --json 2>&1)"
rc_probe_missing=$?
set -e
test "$rc_probe_missing" -eq 2
printf '%s' "$probe_json" | jq -e '.ok == false and .command == "probe" and .data.provider == "mai" and .data.batch.status == "skipped" and .data.fastLlm.status == "skipped" and (.data.userGuidance | length > 0)' >/dev/null

logs_json="$(run_isolated logs --json)"
printf '%s' "$logs_json" | jq -e '.ok == true and .command == "logs" and .data.events == [] and .data.droppedWriteCount == 0' >/dev/null

set +e
run_isolated logs --tail 0 >/dev/null 2>&1
rc_logs_zero=$?
run_isolated logs --tail bad >/dev/null 2>&1
rc_logs_bad=$?
set -e
test "$rc_logs_zero" -eq 1
test "$rc_logs_bad" -eq 1

set +e
run_isolated doctor --strict --json >/dev/null 2>&1
rc_strict=$?
set -e
test "$rc_strict" -eq 0 -o "$rc_strict" -eq 5

echo "L4 E2E passed (binary: $QUILL_BIN)"
