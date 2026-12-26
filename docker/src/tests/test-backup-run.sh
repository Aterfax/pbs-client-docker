#!/bin/bash
# Regression tests for the backup run script (run_include) using stub
# proxmox-backup-client, curl and send-mail-notification binaries.
# Covers failure signalling with and without hooks, last-success marker
# semantics, healthcheck start-ping failure, directory names with spaces,
# archive name collisions, and CRON_BACKUP_ONLY gating.

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN_INCLUDE="${script_dir}/../s6-services/backup/run_include"
BACKUPNOW="${script_dir}/../helper_scripts/backupnow"
LASTBACKUP="${script_dir}/../helper_scripts/lastbackup"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

STUB_BIN="${TMP_ROOT}/bin"
mkdir -p "$STUB_BIN"

cat > "${STUB_BIN}/proxmox-backup-client" <<'EOF'
#!/bin/bash
printf 'ARG:%s\n' "$@" >> "$STUB_CLIENT_LOG"
echo "stub proxmox-backup-client output"
[ -n "${STUB_SNAPSHOT_PATH:-}" ] && echo "Starting backup: $STUB_SNAPSHOT_PATH"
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

cat > "${STUB_BIN}/send-webhook-notification" <<'EOF'
#!/bin/bash
echo "WEBHOOK:$1" >> "$STUB_WEBHOOK_LOG"
exit "${STUB_WEBHOOK_EXIT:-0}"
EOF

chmod +x "${STUB_BIN}/proxmox-backup-client" "${STUB_BIN}/curl" "${STUB_BIN}/send-mail-notification" "${STUB_BIN}/send-webhook-notification"

# Stubs for the S3 FUSE mount path: mounts are marker files in STUB_STATE.
cat > "${STUB_BIN}/rclone" <<'EOF'
#!/bin/bash
echo "rclone $*" >> "$STUB_RCLONE_LOG"
case "$1" in
    lsjson)
        echo '[{"Path":"a.txt","Size":3,"IsDir":false}]'
        ;;
    mount)
        if [ "${STUB_RCLONE_MOUNT_FAIL:-0}" = "1" ]; then
            echo "stub mount failure" >&2
            exit 1
        fi
        name="$(basename "$3")"
        : > "${STUB_STATE}/mounted-${name}"
        while [ -e "${STUB_STATE}/mounted-${name}" ]; do sleep 0.2; done
        ;;
esac
EOF

cat > "${STUB_BIN}/mountpoint" <<'EOF'
#!/bin/bash
path="${@: -1}"
[ -e "${STUB_STATE}/mounted-$(basename "${path}")" ]
EOF

cat > "${STUB_BIN}/fusermount3" <<'EOF'
#!/bin/bash
path="${@: -1}"
rm -f "${STUB_STATE}/mounted-$(basename "${path}")"
EOF

chmod +x "${STUB_BIN}/rclone" "${STUB_BIN}/mountpoint" "${STUB_BIN}/fusermount3"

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
    WEBHOOK_LOG="${CASE_DIR}/webhook.log"
    OUT="${CASE_DIR}/out.log"
    mkdir -p "$BACKUPS"
    export PBS_CLIENT_BACKUPS_DIR="$BACKUPS"
    export PBS_CLIENT_ATTEMPT_FILE="$ATTEMPT"
    export PBS_CLIENT_LAST_SUCCESS_FILE="$SUCCESS"
    export STUB_CLIENT_LOG="$CLIENT_LOG"
    export STUB_CURL_LOG="$CURL_LOG"
    export STUB_MAIL_LOG="$MAIL_LOG"
    export STUB_WEBHOOK_LOG="$WEBHOOK_LOG"
    export STUB_WEBHOOK_EXIT="0"
    export WEBHOOK_URL=""
    export WEBHOOK_ON_SUCCESS="0"
    export WEBHOOK_ON_FAILURE="1"
    export PBS_USER="backup@pbs"
    export PBS_ENDPOINT="pbs.example.invalid"
    export PBS_DATASTORE="test-datastore"
    export PBS_PASSWORD="fake-password"
    export PBS_DATASTORE_NS=""
    export PBS_BACKUP_CMD_APPEND_EXTRA_OPTS=""
    unset PBS_BACKUP_ID PBS_BACKUP_TYPE PBS_CHANGE_DETECTION_MODE \
        PBS_BACKUP_EXCLUDE_PATTERNS PBS_BACKUP_RATE PBS_BACKUP_BURST \
        PBS_CRYPT_MODE PBS_BACKUP_DRY_RUN PBS_SNAPSHOT_COMMENT UNENCRYPTED
    export STUB_SNAPSHOT_PATH=""
    export HEALTHCHECKSHOSTNAME="https://healthchecks.example.invalid"
    export HEALTHCHECKSUUID="00000000-0000-0000-0000-000000000000"
    export HEALTHCHECKS_SELF_HOSTED="true"
    export SMTP_HOST="smtp.example.invalid"
    export EMAIL_ON_SUCCESS="1"
    export EMAIL_ON_FAILURE="1"
    export PRE_HOOK_DIR=""
    export POST_HOOK_DIR=""
    export PRE_HOOKS_MUST_SUCCEED="1"
    export PBS_CLIENT_LOCK_FILE="${CASE_DIR}/backup.lock"
    export CRON_BACKUP_ONLY="0"
    export STUB_EXIT="0"
    export STUB_CURL_FAIL_START="0"
    export S3_SOURCES=""
    export STUB_STATE="${CASE_DIR}/state"
    export STUB_RCLONE_LOG="${CASE_DIR}/rclone.log"
    export STUB_RCLONE_MOUNT_FAIL="0"
    mkdir -p "$STUB_STATE"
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
assert_eq "7" "$rc" "exit code is the backup exit code"
assert_file_contains "$MAIL_LOG" "MAIL:FAILURE" "failure email sent despite hook"
assert_file_contains "$CURL_LOG" "/start" "healthcheck start ping sent"
assert_file_contains "$CURL_LOG" "/7" "healthcheck finish ping sent with failure code"
assert_file_absent_or_empty "$SUCCESS" "last-success marker not updated on failure"
assert_file_exists "$ATTEMPT" "attempt marker exists so cron still runs"

echo "=== no hook, backup fails ==="
setup_case nohook-fail
mkdir -p "${BACKUPS}/data1"
export STUB_EXIT="7"
rc="$(run_backup)"
assert_eq "7" "$rc" "exit code is the backup exit code"
assert_file_contains "$MAIL_LOG" "MAIL:FAILURE" "failure email sent"
assert_file_contains "$CURL_LOG" "/7" "healthcheck finish ping sent with failure code"
assert_file_absent_or_empty "$SUCCESS" "last-success marker not updated on failure"
lastbackup_out="$(bash "$LASTBACKUP")"
assert_eq "No successful backup since container start yet." "$lastbackup_out" "lastbackup does not report the failure as a success"

echo "=== backup succeeds, then a later failure leaves the timestamp alone ==="
setup_case success-then-fail
mkdir -p "${BACKUPS}/data1"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "0" "$rc" "success exits 0"
assert_file_nonempty "$SUCCESS" "last-success marker written on success"
assert_file_contains "$MAIL_LOG" "MAIL:SUCCESS" "success email sent"
assert_file_contains "$CURL_LOG" "/0" "healthcheck finish ping sent with 0"
success_stamp="$(cat "$SUCCESS")"
lastbackup_out="$(bash "$LASTBACKUP")"
assert_eq "$success_stamp" "$lastbackup_out" "lastbackup reports the successful backup"
export STUB_EXIT="7"
rc="$(run_backup)"
assert_eq "7" "$rc" "later failure exits non-zero"
assert_eq "$success_stamp" "$(cat "$SUCCESS")" "last-success timestamp unchanged by later failure"

echo "=== healthcheck start ping failure does not abort the backup ==="
setup_case hc-start-fail
mkdir -p "${BACKUPS}/data1"
export STUB_CURL_FAIL_START="1"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "0" "$rc" "backup still succeeds"
assert_file_contains "$CLIENT_LOG" "ARG:backup" "backup client was invoked"
assert_file_nonempty "$SUCCESS" "last-success marker written"
assert_file_contains "$OUT" "healthchecks start ping failed" "start ping failure logged as warning"

echo "=== directory name with a space stays a single argument ==="
setup_case space-dir
mkdir -p "${BACKUPS}/my data"
export PBS_DATASTORE_NS="my namespace"
export PBS_BACKUP_CMD_APPEND_EXTRA_OPTS="--include-dev /some/path"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "0" "$rc" "backup succeeds"
# The whole target must arrive as one argv element, spaces included.
if grep -qF "my_data.pxar:${BACKUPS}/my data/" "$CLIENT_LOG" \
    && ! grep -qxF "ARG:data/" "$CLIENT_LOG"; then
    pass "space directory target is a single argument"
else
    fail "space directory target is a single argument"
    cat "$CLIENT_LOG"
fi
assert_file_contains "$CLIENT_LOG" "ARG:my namespace" "namespace is a single argument"
assert_file_contains "$CLIENT_LOG" "ARG:--include-dev" "extra opts are word-split (first)"
assert_file_contains "$CLIENT_LOG" "ARG:/some/path" "extra opts are word-split (second)"

echo "=== sanitised archive name collision fails before invoking the client ==="
setup_case collision
mkdir -p "${BACKUPS}/a.b" "${BACKUPS}/a_b"
export STUB_EXIT="0"
rc="$(run_backup)"
if [ "$rc" -ne 0 ]; then pass "collision exits non-zero"; else fail "collision exits non-zero (got 0)"; fi
assert_file_absent_or_empty "$CLIENT_LOG" "backup client not invoked on collision"
assert_file_contains "$OUT" "collision" "collision explained in output"
assert_file_contains "$MAIL_LOG" "MAIL:FAILURE" "failure email sent on collision"
assert_file_contains "$CURL_LOG" "/1" "healthcheck finish ping sent on collision"
assert_file_absent_or_empty "$SUCCESS" "last-success marker not updated on collision"

echo "=== CRON_BACKUP_ONLY=1 skips initial backup, cron run still happens ==="
setup_case cron-only
mkdir -p "${BACKUPS}/data1"
export CRON_BACKUP_ONLY="1"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "0" "$rc" "skipped initial backup exits 0"
assert_file_absent_or_empty "$CLIENT_LOG" "client not invoked on skipped initial backup"
assert_file_exists "$ATTEMPT" "attempt marker created by skipped initial run"
# Simulate the cron invocation: same environment, marker now exists.
rc="$(run_backup)"
assert_eq "0" "$rc" "cron backup exits 0"
assert_file_contains "$CLIENT_LOG" "ARG:backup" "cron backup invoked the client"
assert_file_nonempty "$SUCCESS" "cron backup updated last-success marker"

echo "=== backupnow runs despite CRON_BACKUP_ONLY=1 and propagates failure ==="
setup_case backupnow-fail
mkdir -p "${BACKUPS}/data1"
export CRON_BACKUP_ONLY="1"
export STUB_EXIT="5"
export PBS_CLIENT_RUN_INCLUDE="$RUN_INCLUDE"
bash "$BACKUPNOW" > "$OUT" 2>&1
rc=$?
assert_eq "5" "$rc" "backupnow exit code is the backup exit code"
assert_file_contains "$CLIENT_LOG" "ARG:backup" "backupnow invoked the client"
assert_file_absent_or_empty "$SUCCESS" "failed backupnow does not update last-success marker"
unset PBS_CLIENT_RUN_INCLUDE

echo "=== S3 source mounts, is backed up with manifest, then unmounts ==="
setup_case s3-success
mkdir -p "${BACKUPS}/data1"
export S3_SOURCES="photos=remote1:bucket/photos"
export RCLONE_CONFIG_FILE="${CASE_DIR}/rclone.conf"
echo "[remote1]" > "$RCLONE_CONFIG_FILE"
export S3_FUSE_DEVICE="${CASE_DIR}/fuse"
: > "$S3_FUSE_DEVICE"
export S3_LOCK_FILE="${CASE_DIR}/s3.lock"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "0" "$rc" "backup with S3 source succeeds"
assert_file_contains "$CLIENT_LOG" "backups-s3-photos.pxar:${BACKUPS}/s3-photos/" "S3 mount is a backup target"
assert_file_contains "$CLIENT_LOG" "s3-photos-manifest.pxar:${BACKUPS}/.s3-manifests/s3-photos-manifest/" "S3 manifest is a backup target"
assert_file_contains "$CLIENT_LOG" "ARG:--change-detection-mode=metadata" "metadata change detection appended"
assert_file_contains "$STUB_RCLONE_LOG" "--read-only" "mount is read-only"
if [ ! -e "${BACKUPS}/s3-photos" ]; then pass "mountpoint removed after backup"; else fail "mountpoint removed after backup"; fi
assert_file_nonempty "$SUCCESS" "last-success marker written"

echo "=== S3 mount failure aborts backup with failure signalling ==="
setup_case s3-mount-fail
mkdir -p "${BACKUPS}/data1"
export S3_SOURCES="photos=remote1:bucket/photos"
export RCLONE_CONFIG_FILE="${CASE_DIR}/rclone.conf"
echo "[remote1]" > "$RCLONE_CONFIG_FILE"
export S3_FUSE_DEVICE="${CASE_DIR}/fuse"
: > "$S3_FUSE_DEVICE"
export S3_LOCK_FILE="${CASE_DIR}/s3.lock"
export STUB_RCLONE_MOUNT_FAIL="1"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "1" "$rc" "mount failure exits non-zero"
assert_file_absent_or_empty "$CLIENT_LOG" "backup client not invoked on mount failure"
assert_file_contains "$MAIL_LOG" "MAIL:FAILURE" "failure email sent on mount failure"
assert_file_contains "$CURL_LOG" "/1" "healthcheck finish ping sent on mount failure"
assert_file_absent_or_empty "$SUCCESS" "last-success marker not updated on mount failure"

echo "=== failing pre-hook blocks the backup with failure signalling ==="
setup_case prehook-fail
mkdir -p "${BACKUPS}/data1"
make_pre_hook
cat > "${CASE_DIR}/pre.d/000-hook.sh" <<'HOOK'
#!/usr/bin/env bash
echo "dump failed" >&2
exit 3
HOOK
chmod +x "${CASE_DIR}/pre.d/000-hook.sh"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "1" "$rc" "blocked backup exits non-zero"
assert_file_absent_or_empty "$CLIENT_LOG" "backup client not invoked after pre-hook failure"
assert_file_contains "$OUT" "pre-backup hook failed with exit code 3" "pre-hook failure explained"
assert_file_contains "$MAIL_LOG" "MAIL:FAILURE" "failure email sent on pre-hook failure"
assert_file_contains "$CURL_LOG" "/1" "healthcheck finish ping sent on pre-hook failure"
assert_file_absent_or_empty "$SUCCESS" "last-success marker not updated on pre-hook failure"

echo "=== PRE_HOOKS_MUST_SUCCEED=0 overrides pre-hook blocking ==="
setup_case prehook-override
mkdir -p "${BACKUPS}/data1"
make_pre_hook
cat > "${CASE_DIR}/pre.d/000-hook.sh" <<'HOOK'
#!/usr/bin/env bash
exit 3
HOOK
chmod +x "${CASE_DIR}/pre.d/000-hook.sh"
export PRE_HOOKS_MUST_SUCCEED="0"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "0" "$rc" "backup proceeds despite pre-hook failure when overridden"
assert_file_contains "$CLIENT_LOG" "ARG:backup" "backup client invoked when overridden"
assert_file_contains "$OUT" "PRE_HOOKS_MUST_SUCCEED=0" "override warning logged"
assert_file_nonempty "$SUCCESS" "last-success marker written when overridden"

echo "=== contended backup lock exits 75 without failure signalling ==="
setup_case lock-held
mkdir -p "${BACKUPS}/data1"
export STUB_EXIT="0"
exec 9>"${CASE_DIR}/backup.lock"
flock -x 9
rc="$(run_backup)"
assert_eq "75" "$rc" "contended run exits 75"
assert_file_absent_or_empty "$CLIENT_LOG" "backup client not invoked while lock held"
assert_file_absent_or_empty "$MAIL_LOG" "no failure email while another backup runs"
assert_file_absent_or_empty "$CURL_LOG" "no healthcheck pings while another backup runs"
assert_file_contains "$OUT" "already in progress" "lock contention explained"
flock -u 9
exec 9>&-
rc="$(run_backup)"
assert_eq "0" "$rc" "backup runs once the lock is released"
assert_file_contains "$CLIENT_LOG" "ARG:backup" "backup client invoked after lock release"

echo "=== failing post-hook does not change a successful backup ==="
setup_case posthook-fail
mkdir -p "${BACKUPS}/data1"
mkdir -p "${CASE_DIR}/post.d"
cat > "${CASE_DIR}/post.d/000-hook.sh" <<'HOOK'
#!/usr/bin/env bash
exit 4
HOOK
chmod +x "${CASE_DIR}/post.d/000-hook.sh"
export POST_HOOK_DIR="${CASE_DIR}/post.d"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "0" "$rc" "post-hook failure does not fail the backup"
assert_file_nonempty "$SUCCESS" "last-success marker written despite post-hook failure"
assert_file_contains "$MAIL_LOG" "MAIL:SUCCESS" "success email sent despite post-hook failure"

echo "=== webhook failure notification on backup failure, success off by default ==="
setup_case webhook-fail
mkdir -p "${BACKUPS}/data1"
export WEBHOOK_URL="https://hooks.example.invalid/hook"
export STUB_EXIT="7"
rc="$(run_backup)"
assert_eq "7" "$rc" "exit code is the backup exit code"
assert_file_contains "$WEBHOOK_LOG" "WEBHOOK:FAILURE" "failure webhook sent"
assert_file_contains "$CURL_LOG" "/7" "healthcheck finish ping still sent"

setup_case webhook-success-off
mkdir -p "${BACKUPS}/data1"
export WEBHOOK_URL="https://hooks.example.invalid/hook"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "0" "$rc" "success exits 0"
assert_file_absent_or_empty "$WEBHOOK_LOG" "no success webhook by default"

echo "=== webhook success opt-in, and webhook failure never fails the backup ==="
setup_case webhook-success-on-down
mkdir -p "${BACKUPS}/data1"
export WEBHOOK_URL="https://hooks.example.invalid/hook"
export WEBHOOK_ON_SUCCESS="1"
export STUB_WEBHOOK_EXIT="7"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "0" "$rc" "webhook delivery failure does not fail the backup"
assert_file_contains "$WEBHOOK_LOG" "WEBHOOK:SUCCESS" "success webhook attempted when opted in"
assert_file_contains "$OUT" "Warning: failed to send success webhook" "webhook failure logged as warning"
assert_file_contains "$CURL_LOG" "/0" "healthcheck finish ping still sent after webhook failure"
assert_file_nonempty "$SUCCESS" "last-success marker written despite webhook failure"
echo "=== first-class backup variables compose with extra opts ==="
setup_case first-class-vars
mkdir -p "${BACKUPS}/data1"
export PBS_BACKUP_ID="myhost"
export PBS_BACKUP_TYPE="host"
export PBS_CHANGE_DETECTION_MODE="metadata"
export PBS_BACKUP_EXCLUDE_PATTERNS="/data1/cache
*.tmp"
export PBS_BACKUP_RATE="10MiB"
export PBS_BACKUP_BURST="20MiB"
export PBS_CRYPT_MODE="sign-only"
export PBS_BACKUP_CMD_APPEND_EXTRA_OPTS="--include-dev /some/path"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "0" "$rc" "backup with first-class variables succeeds"
for arg in "--backup-id" "myhost" "--backup-type" "--change-detection-mode" "metadata" \
        "--exclude" "/data1/cache" "*.tmp" "--rate" "10MiB" "--burst" "20MiB" \
        "--crypt-mode" "sign-only" "--include-dev" "/some/path"; do
    assert_file_contains "$CLIENT_LOG" "ARG:$arg" "client receives $arg"
done

echo "=== extra opts override a first-class variable, with warning ==="
setup_case extra-opts-override
mkdir -p "${BACKUPS}/data1"
export PBS_BACKUP_ID="myhost"
export PBS_BACKUP_CMD_APPEND_EXTRA_OPTS="--backup-id otherhost"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "0" "$rc" "backup succeeds"
assert_file_contains "$OUT" "the extra option wins" "override warned"
# The client rejects duplicate single-value parameters, so the
# variable's option must be suppressed entirely, not merely appended
# before the extra option.
id_count="$(grep -c -x 'ARG:--backup-id' "$CLIENT_LOG")"
assert_eq "1" "$id_count" "exactly one --backup-id reaches the client"
last_id="$(grep -A1 -x 'ARG:--backup-id' "$CLIENT_LOG" | tail -1)"
assert_eq "ARG:otherhost" "$last_id" "extra --backup-id is the one used"

echo "=== dry run uploads nothing and does not signal success ==="
setup_case dry-run
mkdir -p "${BACKUPS}/data1"
export PBS_BACKUP_DRY_RUN="1"
export WEBHOOK_URL="https://hooks.example.invalid/hook"
export WEBHOOK_ON_SUCCESS="1"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "0" "$rc" "dry run exits 0"
assert_file_contains "$CLIENT_LOG" "ARG:--dry-run" "client receives --dry-run"
assert_file_absent_or_empty "$SUCCESS" "last-success marker not updated on dry run"
assert_file_absent_or_empty "$MAIL_LOG" "no success email on dry run"
assert_file_absent_or_empty "$WEBHOOK_LOG" "no success webhook on dry run"
assert_file_absent_or_empty "$CURL_LOG" "no healthcheck pings on dry run"

echo "=== snapshot comment sets notes after a successful backup ==="
setup_case snapshot-comment
mkdir -p "${BACKUPS}/data1"
export PBS_BACKUP_ID="myhost"
export PBS_SNAPSHOT_COMMENT="nightly {backup-id} {snapshot}"
export STUB_SNAPSHOT_PATH="host/myhost/2026-01-01T00:00:00Z"
export STUB_EXIT="0"
rc="$(run_backup)"
assert_eq "0" "$rc" "backup with comment succeeds"
assert_file_contains "$CLIENT_LOG" "ARG:notes" "notes update invoked"
assert_file_contains "$CLIENT_LOG" "ARG:nightly myhost host/myhost/2026-01-01T00:00:00Z" "comment template expanded"
assert_file_contains "$OUT" "Snapshot comment set" "comment success logged"

echo "=== invalid first-class variable fails before the client runs ==="
setup_case invalid-var
mkdir -p "${BACKUPS}/data1"
export PBS_CHANGE_DETECTION_MODE="metadta"
export STUB_EXIT="0"
rc="$(run_backup)"
if [ "$rc" -ne 0 ]; then pass "invalid mode exits non-zero"; else fail "invalid mode exits non-zero"; fi
assert_file_absent_or_empty "$CLIENT_LOG" "client not invoked with invalid variable"
assert_file_contains "$OUT" "PBS_CHANGE_DETECTION_MODE" "error names the variable"

echo
if [ "$failures" -eq 0 ]; then
    echo "All backup run tests passed"
    exit 0
else
    echo "${failures} backup run test assertion(s) failed"
    exit 1
fi
