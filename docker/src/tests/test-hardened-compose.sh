#!/usr/bin/env bash
# Assert the hardened compose example keeps its hardening settings and
# does not quietly gain privileges. Arch-independent, no Docker needed.
set -u
cd "$(dirname "$0")/../../.." || exit 1
FILE="docker-compose/docker-compose.hardened.yml"
failures=0

assert_contains() {
    if grep -qF -- "$1" "$FILE"; then
        echo "PASS: $2"
    else
        echo "FAIL: $2 (missing: $1)"
        failures=$((failures + 1))
    fi
}

assert_absent() {
    # Ignore comment lines: the example documents what it drops.
    if grep -vE '^[[:space:]]*#' "$FILE" | grep -qE -- "$1"; then
        echo "FAIL: $2 (found: $1)"
        failures=$((failures + 1))
    else
        echo "PASS: $2"
    fi
}

[ -f "$FILE" ] || { echo "FAIL: $FILE exists"; exit 1; }

assert_contains "read_only: true" "read-only root filesystem"
assert_contains "cap_drop:" "capabilities dropped"
assert_contains "- ALL" "all capabilities dropped"
assert_contains "no-new-privileges:true" "no-new-privileges set"
assert_contains "pids_limit:" "pids limit set"
assert_contains "/run:exec" "tmpfs /run exec for s6"
assert_contains "/etc/cron.d" "tmpfs /etc/cron.d"
assert_contains "/etc/nullmailer" "tmpfs /etc/nullmailer"
assert_contains "/var/spool/nullmailer" "tmpfs nullmailer spool"
assert_contains "target: /tmp" "tmpfs /tmp"
assert_contains ":/backups/test1:ro" "backup sources read-only"
assert_contains "max-size:" "log rotation capped"

assert_absent "^[[:space:]]*cap_add:" "no capabilities added back"
assert_absent "privileged:[[:space:]]*true" "not privileged"
assert_absent "SYS_ADMIN" "no SYS_ADMIN"
assert_absent "/dev/fuse" "no FUSE device (standard image only)"
assert_absent "network_mode:[[:space:]]*host" "no host networking"
assert_absent "pid:[[:space:]]*host" "no host PID namespace"

echo
if [ "$failures" -eq 0 ]; then
    echo "All hardened compose tests passed."
else
    echo "$failures hardened compose test(s) failed."
fi
exit "$failures"
