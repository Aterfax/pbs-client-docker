#!/usr/bin/env bash
# Stub tests for the S3 FUSE mount include. No rclone, FUSE or S3 needed:
# rclone, mountpoint and fusermount3 are replaced with stubs that track
# mounts as marker files.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PASS=0
FAIL=0

ok() {
    PASS=$((PASS + 1))
    echo "ok - $1"
}
not_ok() {
    FAIL=$((FAIL + 1))
    echo "FAIL - $1"
}
assert_eq() { # $1 label, $2 expected, $3 actual
    if [ "$2" = "$3" ]; then ok "$1"; else not_ok "$1 (expected '$2', got '$3')"; fi
}
assert_contains() { # $1 label, $2 haystack file, $3 needle
    if grep -qF -- "$3" "$2" 2>/dev/null; then ok "$1"; else not_ok "$1 ('$3' not in $2)"; fi
}
assert_not_contains() {
    if grep -qF -- "$3" "$2" 2>/dev/null; then not_ok "$1 ('$3' unexpectedly in $2)"; else ok "$1"; fi
}

setup_env() {
    TEST_TMP="$(mktemp -d)"
    export BACKUPS_DIR="${TEST_TMP}/backups"
    mkdir -p "${BACKUPS_DIR}" "${TEST_TMP}/bin" "${TEST_TMP}/state"
    export STUB_STATE="${TEST_TMP}/state"
    export STUB_LOG="${TEST_TMP}/stub.log"
    : > "${STUB_LOG}"
    export RCLONE_CONFIG_FILE="${TEST_TMP}/rclone.conf"
    echo "[remote1]" > "${RCLONE_CONFIG_FILE}"
    export S3_FUSE_DEVICE="${TEST_TMP}/fuse"
    : > "${S3_FUSE_DEVICE}"
    unset S3_SOURCES S3_MANIFEST_MODE S3_MANIFEST_DIR S3_MOUNT_TIMEOUT \
          S3_USE_SERVER_MODTIME S3_MOUNT_EXTRA_OPTS S3_CHANGE_DETECTION_MODE \
          STUB_RCLONE_FAIL STUB_FUSERMOUNT_FAIL STUB_LSJSON_FILE \
          S3_ALLOW_KEY_CONFLICTS

    cat > "${TEST_TMP}/bin/rclone" <<'STUB'
#!/usr/bin/env bash
echo "rclone $*" >> "${STUB_LOG}"
case "$1" in
    lsjson)
        if [ "${STUB_RCLONE_FAIL:-}" = "lsjson" ]; then
            echo "stub lsjson failure" >&2
            exit 1
        fi
        if [ -n "${STUB_LSJSON_FILE:-}" ]; then
            cat "${STUB_LSJSON_FILE}"
        else
            echo '[{"Path":"a.txt","Size":3,"IsDir":false}]'
        fi
        ;;
    mount)
        remote="$2"
        mountpoint="$3"
        name="$(basename "${mountpoint}")"
        if [ "${STUB_RCLONE_FAIL:-}" = "mount" ] || [ "${STUB_RCLONE_FAIL:-}" = "mount-${name}" ]; then
            echo "stub mount failure for ${remote}" >&2
            exit 1
        fi
        : > "${STUB_STATE}/mounted-${name}"
        # Stay alive until the marker is removed by the fusermount stub,
        # like rclone exiting when its mount is torn down.
        while [ -e "${STUB_STATE}/mounted-${name}" ]; do
            sleep 0.2
        done
        ;;
    *)
        echo "stub rclone: unknown command $1" >&2
        exit 1
        ;;
esac
STUB

    cat > "${TEST_TMP}/bin/mountpoint" <<'STUB'
#!/usr/bin/env bash
# mountpoint -q <path>
path="${@: -1}"
[ -e "${STUB_STATE}/mounted-$(basename "${path}")" ]
STUB

    cat > "${TEST_TMP}/bin/fusermount3" <<'STUB'
#!/usr/bin/env bash
echo "fusermount3 $*" >> "${STUB_LOG}"
if [ "${STUB_FUSERMOUNT_FAIL:-}" = "1" ]; then
    exit 1
fi
path="${@: -1}"
rm -f "${STUB_STATE}/mounted-$(basename "${path}")"
STUB

    chmod +x "${TEST_TMP}/bin/"*
    export S3_RCLONE_BIN="${TEST_TMP}/bin/rclone"
    export S3_FUSERMOUNT_BIN="${TEST_TMP}/bin/fusermount3"
    export S3_MOUNTPOINT_BIN="${TEST_TMP}/bin/mountpoint"
    # shellcheck source=/dev/null
    source "${SCRIPT_DIR}/../s6-services/backup/s3_mount_include"
}

teardown_env() {
    s3_unmount_all >/dev/null 2>&1 || true
    rm -rf "${TEST_TMP}"
}

# 1. Disabled: no sources, no-op success, nothing created.
setup_env
s3_mount_all; rc=$?
assert_eq "disabled: mount_all succeeds" 0 "${rc}"
assert_eq "disabled: no mountpoints" "" "$(ls -A "${BACKUPS_DIR}")"
teardown_env

# 2. Validation failures.
setup_env
S3_SOURCES="photos=remote1:bucket"
RCLONE_CONFIG_FILE=""
s3_validate_config >/dev/null 2>&1; rc=$?
assert_eq "validate: missing config file rejected" 1 "${rc}"
RCLONE_CONFIG_FILE="${TEST_TMP}/rclone.conf"
S3_SOURCES="bad name=remote1:bucket"
s3_validate_config >/dev/null 2>&1; rc=$?
assert_eq "validate: bad source name rejected" 1 "${rc}"
S3_SOURCES="a=remote1:bucket,a=remote1:other"
s3_validate_config >/dev/null 2>&1; rc=$?
assert_eq "validate: duplicate name rejected" 1 "${rc}"
S3_SOURCES="a=bucket-without-remote"
s3_validate_config >/dev/null 2>&1; rc=$?
assert_eq "validate: remote without colon rejected" 1 "${rc}"
S3_SOURCES="a=remote1:bucket"
S3_MANIFEST_MODE="everything"
s3_validate_config >/dev/null 2>&1; rc=$?
assert_eq "validate: bad manifest mode rejected" 1 "${rc}"
unset S3_MANIFEST_MODE
S3_FUSE_DEVICE="${TEST_TMP}/no-such-device"
s3_validate_config >/dev/null 2>&1; rc=$?
assert_eq "validate: missing /dev/fuse rejected" 1 "${rc}"
teardown_env

# 3. Happy path: two sources mount, manifests written, clean unmount.
setup_env
S3_SOURCES="photos=remote1:bucket/photos,docs=remote1:docs"
export S3_MOUNT_EXTRA_OPTS="--buffer-size 64M"
s3_mount_all >"${TEST_TMP}/out.log" 2>&1; rc=$?
assert_eq "happy: mount_all succeeds" 0 "${rc}"
assert_eq "happy: two mountpoints" 2 "${#S3_MOUNT_POINTS[@]}"
assert_eq "happy: two manifest dirs" 2 "${#S3_MANIFEST_DIRS[@]}"
[ -f "${BACKUPS_DIR}/.s3-manifests/s3-photos-manifest/manifest.json" ] \
    && ok "happy: manifest.json written" || not_ok "happy: manifest.json written"
assert_contains "happy: manifest header names source" \
    "${BACKUPS_DIR}/.s3-manifests/s3-photos-manifest/manifest.txt" "source=photos"
assert_contains "happy: mount is read-only" "${STUB_LOG}" "--read-only"
assert_contains "happy: server modtime by default" "${STUB_LOG}" "--use-server-modtime"
assert_contains "happy: vfs cache off" "${STUB_LOG}" "--vfs-cache-mode off"
assert_contains "happy: extra opts appended" "${STUB_LOG}" "--buffer-size 64M"
assert_not_contains "happy: basic manifest has no --metadata" "${STUB_LOG}" "--metadata"
assert_contains "happy: basic manifest avoids per-object HEAD" "${STUB_LOG}" "--no-modtime"
s3_unmount_all >"${TEST_TMP}/out2.log" 2>&1; rc=$?
assert_eq "happy: unmount_all succeeds" 0 "${rc}"
[ ! -e "${BACKUPS_DIR}/s3-photos" ] \
    && ok "happy: mountpoint removed after unmount" \
    || not_ok "happy: mountpoint removed after unmount"
[ -f "${BACKUPS_DIR}/.s3-manifests/s3-photos-manifest/manifest.json" ] \
    && ok "happy: manifest survives unmount" || not_ok "happy: manifest survives unmount"
teardown_env

# 4. Manifest modes.
setup_env
S3_SOURCES="photos=remote1:bucket"
S3_MANIFEST_MODE="metadata"
s3_mount_all >/dev/null 2>&1; rc=$?
assert_eq "metadata manifest: mount succeeds" 0 "${rc}"
assert_contains "metadata manifest: --metadata passed" "${STUB_LOG}" "--metadata"
assert_contains "metadata manifest: --hash passed" "${STUB_LOG}" "--hash"
s3_unmount_all >/dev/null 2>&1
teardown_env

setup_env
S3_SOURCES="photos=remote1:bucket"
export S3_MANIFEST_MODE="off"
s3_mount_all >/dev/null 2>&1; rc=$?
assert_eq "manifest off: mount succeeds" 0 "${rc}"
assert_eq "manifest off: no manifest dirs" 0 "${#S3_MANIFEST_DIRS[@]}"
assert_not_contains "manifest off: lsjson not called" "${STUB_LOG}" "lsjson"
s3_unmount_all >/dev/null 2>&1
teardown_env

# 5. Manifest listing failure aborts before mounting anything.
setup_env
S3_SOURCES="photos=remote1:bucket,docs=remote1:docs"
export STUB_RCLONE_FAIL="lsjson"
s3_mount_all >"${TEST_TMP}/out.log" 2>&1; rc=$?
assert_eq "lsjson failure: mount_all fails" 1 "${rc}"
assert_not_contains "lsjson failure: mount never attempted" "${STUB_LOG}" "rclone mount"
[ ! -e "${BACKUPS_DIR}/s3-photos" ] \
    && ok "lsjson failure: no mountpoint left" || not_ok "lsjson failure: no mountpoint left"
teardown_env

# 6. Second mount fails: first is unmounted, overall failure.
setup_env
S3_SOURCES="photos=remote1:bucket,docs=remote1:docs"
export STUB_RCLONE_FAIL="mount-s3-docs"
s3_mount_all >"${TEST_TMP}/out.log" 2>&1; rc=$?
assert_eq "mount failure: mount_all fails" 1 "${rc}"
assert_eq "mount failure: nothing left mounted" 0 "${#S3_MOUNT_POINTS[@]}"
[ ! -e "${STUB_STATE}/mounted-s3-photos" ] \
    && ok "mount failure: first source unmounted" \
    || not_ok "mount failure: first source unmounted"
teardown_env

# 7. Non-empty mountpoint is refused, files untouched.
setup_env
mkdir -p "${BACKUPS_DIR}/s3-photos"
echo precious > "${BACKUPS_DIR}/s3-photos/keep.txt"
S3_SOURCES="photos=remote1:bucket"
s3_mount_all >"${TEST_TMP}/out.log" 2>&1; rc=$?
assert_eq "non-empty mountpoint: mount_all fails" 1 "${rc}"
assert_eq "non-empty mountpoint: file untouched" "precious" \
    "$(cat "${BACKUPS_DIR}/s3-photos/keep.txt")"
teardown_env

# 8. Stale mount from a crashed run is cleared and remounted.
setup_env
mkdir -p "${BACKUPS_DIR}/s3-photos"
: > "${STUB_STATE}/mounted-s3-photos"
S3_SOURCES="photos=remote1:bucket"
s3_mount_all >"${TEST_TMP}/out.log" 2>&1; rc=$?
assert_eq "stale mount: mount_all succeeds" 0 "${rc}"
assert_contains "stale mount: warning logged" "${TEST_TMP}/out.log" "stale mount"
s3_unmount_all >/dev/null 2>&1
teardown_env

# 9. Change detection option mapping.
setup_env
assert_eq "change detection: metadata default" \
    "--change-detection-mode=metadata" "$(s3_change_detection_opt)"
S3_CHANGE_DETECTION_MODE="data"
assert_eq "change detection: data" \
    "--change-detection-mode=data" "$(s3_change_detection_opt)"
export S3_CHANGE_DETECTION_MODE="legacy"
assert_eq "change detection: legacy is empty" "" "$(s3_change_detection_opt)"
teardown_env

# 10. Server modtime can be turned off.
setup_env
S3_SOURCES="photos=remote1:bucket"
export S3_USE_SERVER_MODTIME="0"
s3_mount_all >/dev/null 2>&1; rc=$?
assert_eq "server modtime off: mount succeeds" 0 "${rc}"
assert_not_contains "server modtime off: flag absent" "${STUB_LOG}" "--use-server-modtime"
s3_unmount_all >/dev/null 2>&1
teardown_env

# 11. Lock: a second process cannot take the lock while the first holds it.
setup_env
S3_SOURCES="photos=remote1:bucket"
export S3_LOCK_FILE="${TEST_TMP}/s3.lock"
s3_acquire_lock; rc=$?
assert_eq "lock: first acquire succeeds" 0 "${rc}"
bash -c '
    source "'"${SCRIPT_DIR}"'/../s6-services/backup/s3_mount_include"
    S3_SOURCES="photos=remote1:bucket"
    s3_acquire_lock
' >/dev/null 2>&1; rc=$?
assert_eq "lock: second process refused" 1 "${rc}"
unset S3_LOCK_FILE
teardown_env

# 12. Key conflicts: a and a/b abort before mounting; override downgrades.
setup_env
cat > "${TEST_TMP}/conflict.json" <<'JSON'
[{"Path":"a","Size":1,"IsDir":false},{"Path":"a/b","Size":2,"IsDir":false},{"Path":"c//d","Size":3,"IsDir":false}]
JSON
export STUB_LSJSON_FILE="${TEST_TMP}/conflict.json"
export S3_SOURCES="photos=remote1:bucket"
s3_mount_all >"${TEST_TMP}/out.log" 2>&1; rc=$?
assert_eq "key conflict: mount_all fails" 1 "${rc}"
assert_not_contains "key conflict: mount never attempted" "${STUB_LOG}" "rclone mount"
assert_contains "key conflict: conflicting key named" "${TEST_TMP}/out.log" "a"
export S3_ALLOW_KEY_CONFLICTS="1"
s3_mount_all >"${TEST_TMP}/out2.log" 2>&1; rc=$?
assert_eq "key conflict override: mount succeeds" 0 "${rc}"
assert_contains "key conflict override: warning logged" "${TEST_TMP}/out2.log" "S3_ALLOW_KEY_CONFLICTS=1"
s3_unmount_all >/dev/null 2>&1
teardown_env

echo
echo "${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
