#!/bin/bash
# Regression tests for the backup run script (run_include) using stub
# proxmox-backup-client, curl and send-mail-notification binaries.
# Covers failure signalling with hooks configured and healthcheck
# start-ping failure. Later commits extend this file.

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN_INCLUDE="${script_dir}/../s6-services/backup/run_include"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

STUB_BIN="${TMP_ROOT}/bin"
mkdir -p "$STUB_BIN"

cat > "${STUB_BIN}/proxmox-backup-client" <<'EOF'
#!/bin/bash
printf 'ARG:%s\n' "$@" >> "$STUB_CLIENT_LOG"
echo "stub proxmox-backup-client output"
exit "${STUB_EXIT:-0}"
EOF

cat > "${STUB_BIN}/curl" <<'EOF'
#!/bin/bash
url="${!#}"
echo "CURL:${url}" >> "$STUB_CURL_LOG"
if [ "${STUB_CURL_FAIL_START:-0}" = "1" ] && [[ "$url" == */start ]]; then
    exit 22
fi
exit 0
EOF

cat > "${STUB_BIN}/send-mail-notification" <<'EOF'
#!/bin/bash
echo "MAIL:$1" >> "$STUB_MAIL_LOG"
exit 0
EOF

chmod +x "${STUB_BIN}/proxmox-backup-client" "${STUB_BIN}/curl" "${STUB_BIN}/send-mail-notification"

failures=0

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }

assert_eq() { # expected actual description
    if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (expected '$1', got '$2')"; fi
}

assert_file_contains() { # file fixed-string description
    if [ -f "$1" ] && grep -qF -- "$2" "$1"; then
        pass "$3"
    else
        fail "$3 ('$2' not found in $1)"
    fi
}

assert_file_absent_or_empty() { # file description
    if [ ! -s "$1" ]; then pass "$2"; else fail "$2 ($1 exists and is not empty)"; fi
}

assert_file_exists() { # file description
    if [ -e "$1" ]; then pass "$2"; else fail "$2 ($1 missing)"; fi
}

assert_file_nonempty() { # file description
    if [ -s "$1" ]; then pass "$2"; else fail "$2 ($1 missing or empty)"; fi
}

# Set up a fresh case directory and export the environment run_include needs.
# $1 = case name. Sets CASE_DIR, BACKUPS, ATTEMPT, SUCCESS, logs, OUT.
setup_case() {
    CASE_DIR="${TMP_ROOT}/$1"
    BACKUPS="${CASE_DIR}/backups"
    ATTEMPT="${CASE_DIR}/attempted"
    SUCCESS="${CASE_DIR}/lastrun"
    CLIENT_LOG="${CASE_DIR}/client.log"
    CURL_LOG="${CASE_DIR}/curl.log"
    MAIL_LOG="${CASE_DIR}/mail.log"
    OUT="${CASE_DIR}/out.log"
    mkdir -p "$BACKUPS"
    export PBS_CLIENT_BACKUPS_DIR="$BACKUPS"
    export PBS_CLIENT_ATTEMPT_FILE="$ATTEMPT"
    export PBS_CLIENT_LAST_SUCCESS_FILE="$SUCCESS"
    export STUB_CLIENT_LOG="$CLIENT_LOG"
    export STUB_CURL_LOG="$CURL_LOG"
    export STUB_MAIL_LOG="$MAIL_LOG"
    export PBS_USER="backup@pbs"
    export PBS_ENDPOINT="pbs.example.invalid"
    export PBS_DATASTORE="test-datastore"
    export PBS_PASSWORD="fake-password"
    export PBS_DATASTORE_NS=""
    export PBS_BACKUP_CMD_APPEND_EXTRA_OPTS=""
    export HEALTHCHECKSHOSTNAME="https://healthchecks.example.invalid"
    export HEALTHCHECKSUUID="00000000-0000-0000-0000-000000000000"
    export HEALTHCHECKS_SELF_HOSTED="true"
    export SMTP_HOST="smtp.example.invalid"
    export EMAIL_ON_SUCCESS="1"
    export EMAIL_ON_FAILURE="1"
    export PRE_HOOK_DIR=""
    export POST_HOOK_DIR=""
    export CRON_BACKUP_ONLY="0"
    export STUB_EXIT="0"
    export STUB_CURL_FAIL_START="0"
    export PATH="${STUB_BIN}:/usr/bin:/bin"
}

run_backup() {
    bash "$RUN_INCLUDE" > "$OUT" 2>&1
    echo $?
}

make_pre_hook() {
    mkdir -p "${CASE_DIR}/pre.d"
    cat > "${CASE_DIR}/pre.d/000-hook.sh" <<'EOF'
#!/usr/bin/env bash
echo "pre hook ran"
EOF
    chmod +x "${CASE_DIR}/pre.d/000-hook.sh"
    export PRE_HOOK_DIR="${CASE_DIR}/pre.d"
}

echo "=== hook present, backup fails: failure signalling must still fire ==="
setup_case hook-fail
mkdir -p "${BACKUPS}/data1"
make_pre_hook
export STUB_EXIT="7"
rc="$(run_backup)"
assert_file_contains "$MAIL_LOG" "MAIL:FAILURE" "failure email sent despite hook"
assert_file_contains "$CURL_LOG" "/start" "healthcheck start ping sent"
assert_file_contains "$CURL_LOG" "/7" "healthcheck finish ping sent with failure code"


echo "=== healthcheck start ping failure does not abort the backup ==="
setup_case hc-start-fail
mkdir -p "${BACKUPS}/data1"
export STUB_CURL_FAIL_START="1"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "0" "$rc" "backup still succeeds"
assert_file_contains "$CLIENT_LOG" "ARG:backup" "backup client was invoked"
assert_file_contains "$OUT" "healthchecks start ping failed" "start ping failure logged as warning"


echo
if [ "$failures" -eq 0 ]; then
    echo "All backup run tests passed"
    exit 0
else
    echo "${failures} backup run test assertion(s) failed"
    exit 1
fi
