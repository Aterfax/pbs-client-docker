#!/bin/bash
# Regression tests for the healthcheck helper using a fake /proc and a
# fake last-success marker. The contract under test: the probe fails
# only when the container itself is broken (cron not running and no
# backup work in progress); a failed, stale or missing backup is
# reported but exits 0 unless HEALTHCHECK_STALE_BACKUP_FAILS=1 opts
# in. Cron starts only after the start-up backup oneshot completes,
# so that oneshot, or a proxmox-backup-client process, must pass the
# probe however long the first backup takes, or an orchestrator
# enforcing the health deadline restart-loops the container.

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HEALTHCHECK="${script_dir}/../helper_scripts/healthcheck"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
assert_eq() {
    if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (expected '$1', got '$2')"; fi
}
assert_contains() {
    case "$1" in
        *"$2"*) pass "$3" ;;
        *) fail "$3 ('$2' not in output: $1)" ;;
    esac
}

setup_case() {
    CASE_DIR="${TMP_ROOT}/$1"
    mkdir -p "${CASE_DIR}/proc/1" "${CASE_DIR}/proc/2"
    echo "s6-svscan" > "${CASE_DIR}/proc/1/comm"
    echo "cron" > "${CASE_DIR}/proc/2/comm"
    export PBS_CLIENT_PROC_DIR="${CASE_DIR}/proc"
    export PBS_CLIENT_LAST_SUCCESS_FILE="${CASE_DIR}/lastrun"
    export HEALTHCHECK_STALE_BACKUP_FAILS="0"
    export HEALTHCHECK_MAX_BACKUP_AGE_HOURS="48"
    rm -f "$PBS_CLIENT_LAST_SUCCESS_FILE"
}

run_healthcheck() {
    OUT="$(bash "$HEALTHCHECK" 2>&1)"
    RC=$?
}

echo "=== cron running, recent success: healthy ==="
setup_case recent
date +"%Y-%m-%d %H:%M:%S" > "$PBS_CLIENT_LAST_SUCCESS_FILE"
run_healthcheck; rc="$RC"
assert_eq "0" "$rc" "recent success exits 0"
assert_contains "$OUT" "cron: running" "cron reported running"
assert_contains "$OUT" "backup status: ok" "backup status ok"

echo "=== cron running, no success yet: reported, still healthy ==="
setup_case none
run_healthcheck; rc="$RC"
assert_eq "0" "$rc" "missing backup does not fail the probe by default"
assert_contains "$OUT" "none since container start" "missing backup reported"
assert_contains "$OUT" "not failing the healthcheck" "non-failing stale backup explained"

echo "=== cron running, stale success: reported, still healthy by default ==="
setup_case stale
date -d "100 hours ago" +"%Y-%m-%d %H:%M:%S" > "$PBS_CLIENT_LAST_SUCCESS_FILE"
run_healthcheck; rc="$RC"
assert_eq "0" "$rc" "stale backup does not fail the probe by default"
assert_contains "$OUT" "100h ago" "backup age reported"
assert_contains "$OUT" "backup status: stale" "stale backup reported"

echo "=== stale backup fails only when opted in ==="
setup_case stale-optin
date -d "100 hours ago" +"%Y-%m-%d %H:%M:%S" > "$PBS_CLIENT_LAST_SUCCESS_FILE"
export HEALTHCHECK_STALE_BACKUP_FAILS="1"
run_healthcheck; rc="$RC"
assert_eq "1" "$rc" "stale backup fails when HEALTHCHECK_STALE_BACKUP_FAILS=1"
setup_case missing-optin
export HEALTHCHECK_STALE_BACKUP_FAILS="1"
run_healthcheck; rc="$RC"
assert_eq "1" "$rc" "missing backup fails when HEALTHCHECK_STALE_BACKUP_FAILS=1"
setup_case recent-optin
date +"%Y-%m-%d %H:%M:%S" > "$PBS_CLIENT_LAST_SUCCESS_FILE"
export HEALTHCHECK_STALE_BACKUP_FAILS="1"
run_healthcheck; rc="$RC"
assert_eq "0" "$rc" "recent backup passes when HEALTHCHECK_STALE_BACKUP_FAILS=1"

echo "=== cron not running: container broken, probe fails ==="
setup_case no-cron
echo "bash" > "${CASE_DIR}/proc/2/comm"
date +"%Y-%m-%d %H:%M:%S" > "$PBS_CLIENT_LAST_SUCCESS_FILE"
run_healthcheck; rc="$RC"
assert_eq "1" "$rc" "missing cron fails the probe"
assert_contains "$OUT" "NOT RUNNING" "missing cron reported"

echo "=== start-up backup oneshot running, cron not yet started: healthy ==="
setup_case startup-backup
echo "bash" > "${CASE_DIR}/proc/2/comm"
printf 'bash\0/etc/s6-overlay/s6-rc.d/backup/run\0' > "${CASE_DIR}/proc/2/cmdline"
run_healthcheck; rc="$RC"
assert_eq "0" "$rc" "start-up backup in progress passes the probe"
assert_contains "$OUT" "not yet started (start-up backup in progress)" "start-up backup reported"
assert_contains "$OUT" "backup: in progress" "backup in progress reported"

echo "=== PBS client running, cron not running: healthy ==="
setup_case client-running
echo "bash" > "${CASE_DIR}/proc/2/comm"
mkdir -p "${CASE_DIR}/proc/3"
# comm truncates proxmox-backup-client to 15 characters.
echo "proxmox-backup-" > "${CASE_DIR}/proc/3/comm"
run_healthcheck; rc="$RC"
assert_eq "0" "$rc" "PBS client in progress passes the probe"
assert_contains "$OUT" "proxmox-backup-client process is running" "PBS client reported"

echo "=== scheduled backup wrapper alone does not mask dead cron ==="
setup_case run-include-only
echo "bash" > "${CASE_DIR}/proc/2/comm"
printf 'bash\0/etc/s6-overlay/s6-rc.d/backup/run_include\0' > "${CASE_DIR}/proc/2/cmdline"
date +"%Y-%m-%d %H:%M:%S" > "$PBS_CLIENT_LAST_SUCCESS_FILE"
run_healthcheck; rc="$RC"
assert_eq "1" "$rc" "run_include without cron or client fails the probe"

echo "=== backup in progress suppresses stale-backup opt-in failure ==="
setup_case startup-stale-optin
echo "bash" > "${CASE_DIR}/proc/2/comm"
printf 'bash\0/etc/s6-overlay/s6-rc.d/backup/run\0' > "${CASE_DIR}/proc/2/cmdline"
export HEALTHCHECK_STALE_BACKUP_FAILS="1"
run_healthcheck; rc="$RC"
assert_eq "0" "$rc" "missing backup does not fail during start-up backup, even opted in"
assert_contains "$OUT" "not failing the healthcheck while a backup is in progress" "suppression explained"
setup_case client-stale-optin
date -d "100 hours ago" +"%Y-%m-%d %H:%M:%S" > "$PBS_CLIENT_LAST_SUCCESS_FILE"
mkdir -p "${CASE_DIR}/proc/3"
echo "proxmox-backup-" > "${CASE_DIR}/proc/3/comm"
export HEALTHCHECK_STALE_BACKUP_FAILS="1"
run_healthcheck; rc="$RC"
assert_eq "0" "$rc" "stale backup does not fail while PBS client is running, even opted in"

echo "=== help and argument validation ==="
setup_case args
OUT="$(bash "$HEALTHCHECK" --help 2>&1)"; rc=$?
assert_eq "0" "$rc" "--help exits 0"
assert_contains "$OUT" "Usage: healthcheck" "--help prints usage"
OUT="$(bash "$HEALTHCHECK" bogus 2>&1)"; rc=$?
assert_eq "2" "$rc" "unknown argument exits 2"

echo
if [ "$failures" -eq 0 ]; then
    echo "All healthcheck tests passed"
    exit 0
else
    echo "${failures} healthcheck test assertion(s) failed"
    exit 1
fi
