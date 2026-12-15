#!/bin/bash
# Tests for the key_setup service script, covering the PBS_MASTER_KEY modes
# (unset defaults to on, plus explicit on/off), partial master pair handling, and the UNENCRYPTED skip.
# A stub expect binary stands in for the real expect scripts: client_key
# creates encryption-key.json, client_master_key creates the master pair.

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KEY_SETUP_RUN="${script_dir}/../s6-services/key_setup/run"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

STUB_BIN="${TMP_ROOT}/bin"
mkdir -p "$STUB_BIN"

cat > "${STUB_BIN}/expect" <<'EOF'
#!/bin/bash
echo "EXPECT:$(basename "$1")" >> "$STUB_EXPECT_LOG"
case "$(basename "$1")" in
    client_key)
        echo "stub-encryption-key" > "${PBS_CLIENT_CONFIG_DIR}/encryption-key.json"
        ;;
    client_master_key)
        echo "stub-master-private" > master-private.pem
        echo "stub-master-public" > master-public.pem
        ;;
    *)
        echo "unexpected expect script: $1" >&2
        exit 1
        ;;
esac
exit 0
EOF
chmod +x "${STUB_BIN}/expect"

failures=0

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }

assert_eq() { # expected actual description
    if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (expected '$1', got '$2')"; fi
}

assert_nonzero() { # actual description
    if [ "$1" -ne 0 ]; then pass "$2"; else fail "$2 (expected non-zero, got 0)"; fi
}

assert_exists() { # file description
    if [ -e "$1" ]; then pass "$2"; else fail "$2 ($1 missing)"; fi
}

assert_absent() { # file description
    if [ ! -e "$1" ]; then pass "$2"; else fail "$2 ($1 exists)"; fi
}

assert_content() { # file expected-content description
    if [ -f "$1" ] && [ "$(cat "$1")" = "$2" ]; then
        pass "$3"
    else
        fail "$3 ($1 content is not '$2')"
    fi
}

assert_output_contains() { # fixed-string description
    if grep -qF -- "$1" "$OUT"; then pass "$2"; else fail "$2 ('$1' not in output)"; fi
}

assert_expect_called() { # script-name description
    if [ -f "$EXPECT_LOG" ] && grep -qF "EXPECT:$1" "$EXPECT_LOG"; then
        pass "$2"
    else
        fail "$2 (expect $1 not called)"
    fi
}

assert_expect_not_called() { # script-name description
    if [ ! -f "$EXPECT_LOG" ] || ! grep -qF "EXPECT:$1" "$EXPECT_LOG"; then
        pass "$2"
    else
        fail "$2 (expect $1 was called)"
    fi
}

# Fresh case directory. $1 = case name. Sets CONFIG, EXPECT_LOG, OUT.
setup_case() {
    CASE_DIR="${TMP_ROOT}/$1"
    CONFIG="${CASE_DIR}/config"
    EXPECT_LOG="${CASE_DIR}/expect.log"
    OUT="${CASE_DIR}/out.log"
    mkdir -p "$CONFIG"
    export PBS_CLIENT_CONFIG_DIR="$CONFIG"
    export PBS_CLIENT_EXPECT_BIN="${STUB_BIN}/expect"
    export PBS_CLIENT_KEY_SETUP_DIR="${CASE_DIR}/key_setup"
    export PBS_CLIENT_LOGGER_FUNCTION="${script_dir}/../helper_scripts/logger_function"
    export STUB_EXPECT_LOG="$EXPECT_LOG"
    export UNENCRYPTED="0"
    unset PBS_MASTER_KEY
}

run_key_setup() {
    bash "$KEY_SETUP_RUN" > "$OUT" 2>&1
    rc=$?
    # The service logs through a process substitution, so output can land
    # slightly after the script exits. Give the logger a moment to flush.
    sleep 0.3
    echo "$rc"
}

make_existing_pair() {
    echo "existing-private" > "${CONFIG}/master-private.pem"
    echo "existing-public" > "${CONFIG}/master-public.pem"
    echo "existing-encryption-key" > "${CONFIG}/encryption-key.json"
}

echo "=== fresh install, PBS_MASTER_KEY unset: defaults to on, master pair generated ==="
setup_case fresh-unset
rc="$(run_key_setup)"
assert_eq "0" "$rc" "exits 0"
assert_exists "${CONFIG}/encryption-key.json" "encryption key generated"
assert_expect_called "client_key" "encryption key generation ran"
assert_expect_called "client_master_key" "master key generation ran by default"
assert_content "${CONFIG}/master-private.pem" "stub-master-private" "master private key generated"
assert_content "${CONFIG}/master-public.pem" "stub-master-public" "master public key generated"
assert_output_contains "Master key mode: on (PBS_MASTER_KEY=unset)" "default mode logged"

echo "=== fresh install, PBS_MASTER_KEY=on: master pair generated ==="
setup_case fresh-on
export PBS_MASTER_KEY="on"
rc="$(run_key_setup)"
assert_eq "0" "$rc" "exits 0"
assert_exists "${CONFIG}/encryption-key.json" "encryption key generated"
assert_expect_called "client_master_key" "master key generation ran"
assert_content "${CONFIG}/master-private.pem" "stub-master-private" "master private key generated"
assert_content "${CONFIG}/master-public.pem" "stub-master-public" "master public key generated"
assert_output_contains "Master key mode: on" "active mode logged"

echo "=== fresh install, PBS_MASTER_KEY=off: nothing master related generated ==="
setup_case fresh-off
export PBS_MASTER_KEY="off"
rc="$(run_key_setup)"
assert_eq "0" "$rc" "exits 0"
assert_exists "${CONFIG}/encryption-key.json" "encryption key still generated"
assert_expect_not_called "client_master_key" "master key generation did not run"
assert_absent "${CONFIG}/master-private.pem" "no master private key"
assert_absent "${CONFIG}/master-public.pem" "no master public key"
assert_output_contains "Master key mode: off" "active mode logged"

echo "=== existing pair, unset: pair kept unchanged ==="
setup_case existing-unset
make_existing_pair
rc="$(run_key_setup)"
assert_eq "0" "$rc" "exits 0"
assert_expect_not_called "client_master_key" "master key generation did not run"
assert_content "${CONFIG}/master-private.pem" "existing-private" "private key unchanged"
assert_content "${CONFIG}/master-public.pem" "existing-public" "public key unchanged"
assert_output_contains "PBS_MASTER_KEY=off" "opt-out hint logged"

echo "=== existing pair, on: pair kept unchanged ==="
setup_case existing-on
make_existing_pair
export PBS_MASTER_KEY="on"
rc="$(run_key_setup)"
assert_eq "0" "$rc" "exits 0"
assert_expect_not_called "client_master_key" "master key generation did not run"
assert_content "${CONFIG}/master-private.pem" "existing-private" "private key unchanged"
assert_content "${CONFIG}/master-public.pem" "existing-public" "public key unchanged"

echo "=== existing pair, off: public renamed aside, private untouched, idempotent ==="
setup_case existing-off
make_existing_pair
export PBS_MASTER_KEY="off"
rc="$(run_key_setup)"
assert_eq "0" "$rc" "exits 0"
assert_absent "${CONFIG}/master-public.pem" "public key renamed away"
assert_content "${CONFIG}/master-public.pem.disabled" "existing-public" "public key preserved as .disabled"
assert_content "${CONFIG}/master-private.pem" "existing-private" "private key untouched"
assert_output_contains "WARNING" "rename logged loudly"
# Second run must be a no-op success, leaving the private-only state alone.
rc="$(run_key_setup)"
assert_eq "0" "$rc" "second run exits 0"
assert_absent "${CONFIG}/master-public.pem" "public key still absent on second run"
assert_content "${CONFIG}/master-public.pem.disabled" "existing-public" ".disabled file unchanged on second run"
assert_content "${CONFIG}/master-private.pem" "existing-private" "private key still untouched"

echo "=== existing pair, off, .disabled already taken: timestamped suffix, no overwrite ==="
setup_case existing-off-disabled-taken
make_existing_pair
echo "older-disabled" > "${CONFIG}/master-public.pem.disabled"
export PBS_MASTER_KEY="off"
rc="$(run_key_setup)"
assert_eq "0" "$rc" "exits 0"
assert_absent "${CONFIG}/master-public.pem" "public key renamed away"
assert_content "${CONFIG}/master-public.pem.disabled" "older-disabled" "pre-existing .disabled not overwritten"
renamed_count="$(find "$CONFIG" -name 'master-public.pem.disabled.*' | wc -l)"
assert_eq "1" "$renamed_count" "public key renamed to a timestamped suffix"
renamed_file="$(find "$CONFIG" -name 'master-public.pem.disabled.*')"
assert_content "$renamed_file" "existing-public" "timestamped file holds the public key"

echo "=== partial pair (private only), unset: non-zero exit ==="
setup_case partial-private-unset
echo "existing-encryption-key" > "${CONFIG}/encryption-key.json"
echo "existing-private" > "${CONFIG}/master-private.pem"
rc="$(run_key_setup)"
assert_nonzero "$rc" "exits non-zero"
assert_output_contains "only one of the master keyfiles exists" "partial pair explained"
assert_output_contains "${CONFIG}/master-private.pem" "private key path named in error"
assert_output_contains "${CONFIG}/master-public.pem" "public key path named in error"
assert_content "${CONFIG}/master-private.pem" "existing-private" "private key untouched"

echo "=== partial pair (public only), on: non-zero exit ==="
setup_case partial-public-on
echo "existing-encryption-key" > "${CONFIG}/encryption-key.json"
echo "existing-public" > "${CONFIG}/master-public.pem"
export PBS_MASTER_KEY="on"
rc="$(run_key_setup)"
assert_nonzero "$rc" "exits non-zero"
assert_output_contains "${CONFIG}/master-private.pem" "private key path named in error"
assert_output_contains "${CONFIG}/master-public.pem" "public key path named in error"
assert_content "${CONFIG}/master-public.pem" "existing-public" "public key untouched"

echo "=== public only, off: renamed aside, exits 0 ==="
setup_case public-only-off
echo "existing-encryption-key" > "${CONFIG}/encryption-key.json"
echo "existing-public" > "${CONFIG}/master-public.pem"
export PBS_MASTER_KEY="off"
rc="$(run_key_setup)"
assert_eq "0" "$rc" "exits 0"
assert_absent "${CONFIG}/master-public.pem" "public key renamed away"
assert_content "${CONFIG}/master-public.pem.disabled" "existing-public" "public key preserved as .disabled"

echo "=== invalid PBS_MASTER_KEY (auto is not a value): non-zero exit, nothing generated ==="
setup_case invalid-value
export PBS_MASTER_KEY="auto"
rc="$(run_key_setup)"
assert_nonzero "$rc" "exits non-zero"
assert_output_contains "not a valid value" "invalid value explained"
assert_absent "${CONFIG}/encryption-key.json" "encryption key not generated"
assert_absent "${CONFIG}/master-private.pem" "no master private key"
assert_absent "${CONFIG}/master-public.pem" "no master public key"
assert_expect_not_called "client_key" "encryption key generation did not run"
assert_expect_not_called "client_master_key" "master key generation did not run"

echo "=== UNENCRYPTED=1: key setup skipped entirely ==="
setup_case unencrypted
export UNENCRYPTED="1"
export PBS_MASTER_KEY="on"
rc="$(run_key_setup)"
assert_eq "0" "$rc" "exits 0"
assert_absent "${CONFIG}/encryption-key.json" "encryption key not generated"
assert_absent "${CONFIG}/master-public.pem" "no master public key"
assert_expect_not_called "client_key" "encryption key generation did not run"
assert_expect_not_called "client_master_key" "master key generation did not run"

echo
if [ "$failures" -eq 0 ]; then
    echo "All key setup tests passed"
    exit 0
else
    echo "${failures} key setup test assertion(s) failed"
    exit 1
fi
