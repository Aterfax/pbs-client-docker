#!/bin/bash
# Regression tests for the pbs-key helper with a stub
# proxmox-backup-client. The contracts under test: help and usage
# errors never touch key material, paperkey only prints after
# confirmation, and recover-master never clobbers an existing
# encryption key without confirmation and a backup copy.

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PBS_KEY="${script_dir}/helper_scripts/pbs-key"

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
assert_not_contains() {
    case "$1" in
        *"$2"*) fail "$3 ('$2' unexpectedly in output: $1)" ;;
        *) pass "$3" ;;
    esac
}

setup_case() {
    CASE_DIR="${TMP_ROOT}/$1"
    mkdir -p "${CASE_DIR}/config" "${CASE_DIR}/bin"
    export PBS_CLIENT_CONFIG_DIR="${CASE_DIR}/config"
    export UNENCRYPTED=""
    export PBS_MASTER_KEY=""
    CLIENT_LOG="${CASE_DIR}/client.log"
    : > "$CLIENT_LOG"
    cat > "${CASE_DIR}/bin/proxmox-backup-client" <<'STUB'
#!/bin/bash
echo "ARG:$*" >> "$CLIENT_LOG"
case "$1 $2" in
    "key show")
        echo "Fingerprint: aa:bb:cc"
        ;;
    "key paperkey")
        echo "PAPERKEY-TEXT-OUTPUT"
        ;;
    "key import-with-master-key")
        if [ "${STUB_IMPORT_FAIL:-0}" = "1" ]; then
            echo "stub import failure" >&2
            exit 1
        fi
        echo '{"recovered":true}' > "$3"
        ;;
    *)
        echo "unexpected stub invocation: $*" >&2
        exit 99
        ;;
esac
STUB
    chmod +x "${CASE_DIR}/bin/proxmox-backup-client"
    export CLIENT_LOG
    export PATH="${CASE_DIR}/bin:$PATH"
    export STUB_IMPORT_FAIL=0
}

run_key() {
    OUT="$(printf '%s' "${STDIN:-}" | bash "$PBS_KEY" "$@" 2>&1)"
    RC=$?
    STDIN=""
}

make_keys() {
    echo '{"key":1}' > "${CASE_DIR}/config/encryption-key.json"
    echo "PRIVATE" > "${CASE_DIR}/config/master-private.pem"
    echo "PUBLIC" > "${CASE_DIR}/config/master-public.pem"
}

echo "=== help and usage errors touch nothing ==="
setup_case help
run_key --help
assert_eq "0" "$RC" "--help exits 0"
assert_contains "$OUT" "recover-master" "help documents recover-master"
run_key
assert_eq "2" "$RC" "no subcommand is a usage error"
run_key frobnicate
assert_eq "2" "$RC" "unknown subcommand is a usage error"
run_key show extra
assert_eq "2" "$RC" "show with an argument is a usage error"
run_key paperkey bogus --yes
assert_eq "2" "$RC" "paperkey with a bad key name is a usage error"
run_key recover-master --bogus
assert_eq "2" "$RC" "recover-master with a bad option is a usage error"
assert_eq "" "$(cat "$CLIENT_LOG")" "client never invoked for help/usage errors"

echo "=== show reports presence, mode and fingerprint, no private material ==="
setup_case show
make_keys
run_key show
assert_eq "0" "$RC" "show exits 0 with all keys present"
assert_contains "$OUT" "Encryption key: present" "encryption key reported present"
assert_contains "$OUT" "Master private key: present" "master private key reported present"
assert_contains "$OUT" "Fingerprint: aa:bb:cc" "fingerprint shown via client key show"
assert_contains "$OUT" "Master public key sha256:" "public key hash shown"
assert_not_contains "$OUT" "PRIVATE" "private key material never printed by show"

echo "=== show with missing encryption key explains recovery ==="
setup_case show-missing
run_key show
assert_eq "1" "$RC" "show exits 1 when encryption key missing"
assert_contains "$OUT" "recover-master" "recovery route explained"

echo "=== show with UNENCRYPTED=1 needs no key ==="
setup_case show-unencrypted
export UNENCRYPTED=1
run_key show
assert_eq "0" "$RC" "show exits 0 when unencrypted"
assert_contains "$OUT" "DISABLED" "unencrypted mode reported"
assert_eq "" "$(cat "$CLIENT_LOG")" "client not invoked when unencrypted"

echo "=== paperkey requires confirmation ==="
setup_case paperkey
make_keys
STDIN="no
"
run_key paperkey
assert_eq "1" "$RC" "paperkey aborts on no"
assert_not_contains "$OUT" "PAPERKEY-TEXT-OUTPUT" "nothing printed after no"
STDIN=""
run_key paperkey
assert_eq "1" "$RC" "paperkey aborts on EOF"
assert_not_contains "$OUT" "PAPERKEY-TEXT-OUTPUT" "nothing printed after EOF"
STDIN="yes
"
run_key paperkey
assert_eq "0" "$RC" "paperkey proceeds on yes"
assert_contains "$OUT" "PAPERKEY-TEXT-OUTPUT" "paper copy printed after yes"
run_key paperkey master --yes
assert_eq "0" "$RC" "paperkey master --yes proceeds"
assert_contains "$(cat "$CLIENT_LOG")" "master-private.pem" "master paperkey targets the private key"

echo "=== paperkey missing key and unencrypted errors ==="
setup_case paperkey-missing
run_key paperkey --yes
assert_eq "1" "$RC" "paperkey with no key exits 1"
make_keys
export UNENCRYPTED=1
run_key paperkey --yes
assert_eq "1" "$RC" "paperkey encryption refused when UNENCRYPTED=1"

echo "=== recover-master into empty config ==="
setup_case recover
echo "PRIVATE" > "${CASE_DIR}/config/master-private.pem"
echo "RSAENCRYPTED" > "${CASE_DIR}/rsa-encrypted.key"
run_key recover-master "${CASE_DIR}/rsa-encrypted.key"
assert_eq "0" "$RC" "recovery succeeds with no existing key"
assert_contains "$(cat "${CASE_DIR}/config/encryption-key.json")" "recovered" "recovered key installed"
assert_contains "$OUT" "PBS_ENCRYPTION_PASSWORD" "next step explained"

echo "=== recover-master refuses to clobber without confirmation ==="
setup_case recover-clobber
make_keys
echo "RSAENCRYPTED" > "${CASE_DIR}/rsa-encrypted.key"
STDIN="no
"
run_key recover-master "${CASE_DIR}/rsa-encrypted.key"
assert_eq "1" "$RC" "recovery aborts on no when key exists"
assert_contains "$(cat "${CASE_DIR}/config/encryption-key.json")" '"key":1' "existing key untouched after no"
run_key recover-master "${CASE_DIR}/rsa-encrypted.key" --yes
assert_eq "0" "$RC" "recovery with --yes replaces existing key"
assert_contains "$(cat "${CASE_DIR}/config/encryption-key.json")" "recovered" "recovered key installed over old"
backup_count="$(find "${CASE_DIR}/config" -name 'encryption-key.json.bak-*' | wc -l)"
assert_eq "1" "$backup_count" "old key kept as timestamped backup"

echo "=== recover-master failure leaves existing key untouched ==="
setup_case recover-fail
make_keys
echo "RSAENCRYPTED" > "${CASE_DIR}/rsa-encrypted.key"
export STUB_IMPORT_FAIL=1
run_key recover-master "${CASE_DIR}/rsa-encrypted.key" --yes
assert_eq "1" "$RC" "failed import exits 1"
assert_contains "$(cat "${CASE_DIR}/config/encryption-key.json")" '"key":1' "existing key untouched after failed import"
backup_count="$(find "${CASE_DIR}/config" -name 'encryption-key.json.bak-*' | wc -l)"
assert_eq "0" "$backup_count" "no backup churn on failed import"

echo "=== recover-master missing inputs explain themselves ==="
setup_case recover-missing
run_key recover-master
assert_eq "1" "$RC" "no rsa-encrypted.key exits 1"
assert_contains "$OUT" "restore-backup" "restore route explained"
echo "RSAENCRYPTED" > "${CASE_DIR}/rsa-encrypted.key"
run_key recover-master "${CASE_DIR}/rsa-encrypted.key"
assert_eq "1" "$RC" "no master private key exits 1"
assert_contains "$OUT" "master-private.pem" "missing master key explained"
export UNENCRYPTED=1
echo "PRIVATE" > "${CASE_DIR}/config/master-private.pem"
run_key recover-master "${CASE_DIR}/rsa-encrypted.key"
assert_eq "1" "$RC" "recover refused when UNENCRYPTED=1"

echo
if [ "$failures" -eq 0 ]; then
    echo "All pbs-key tests passed."
else
    echo "$failures pbs-key test(s) FAILED."
    exit 1
fi
