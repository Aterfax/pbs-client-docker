#!/bin/bash
# Tests for secret source handling in setup_check/run_include: _FILE
# sources (Docker secrets), PBS_API_KEY_SECRET{,_FILE} aliasing, empty
# variables not shadowing _FILE sources, and early validation.

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN_INCLUDE="${script_dir}/../s6-services/setup_check/run_include"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT
echo "secret" > "${TMP_ROOT}/secret"
echo "api-secret" > "${TMP_ROOT}/api-secret"
echo "encryption-secret" > "${TMP_ROOT}/encryption-secret"

failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
assert_contains() { # haystack needle description
    case "$1" in *"$2"*) pass "$3" ;; *) fail "$3 ('$2' not in output: $1)" ;; esac
}
assert_not_contains() {
    case "$1" in *"$2"*) fail "$3 ('$2' unexpectedly in output: $1)" ;; *) pass "$3" ;; esac
}

assert_rc() { # 0|nonzero description
    if { [ "$1" = 0 ] && [ "$RC" -eq 0 ]; } || { [ "$1" != 0 ] && [ "$RC" -ne 0 ]; }; then
        pass "$2"
    else
        fail "$2 (exit $RC: $OUT)"
    fi
}

# Source run_include in a clean subshell with the given VAR=value pairs,
# then print the resulting secret variables. Sets OUT and RC.
run_check() {
    OUT="$(env -i PATH="$PATH" PBS_USER="backup@pbs" PBS_ENDPOINT="pbs.example.invalid" \
        PBS_DATASTORE="test-datastore" "$@" bash -c '
        source "$1" || exit $?
        echo "PBS_PASSWORD=${PBS_PASSWORD-unset}"
        echo "PBS_PASSWORD_FILE=${PBS_PASSWORD_FILE-unset}"
        echo "PBS_ENCRYPTION_PASSWORD=${PBS_ENCRYPTION_PASSWORD-unset}"
        echo "PBS_ENCRYPTION_PASSWORD_FILE=${PBS_ENCRYPTION_PASSWORD_FILE-unset}"
    ' _ "$RUN_INCLUDE" 2>&1)"
    RC=$?
}

echo "=== password from file only, empty plain variable does not shadow it ==="
run_check PBS_PASSWORD= PBS_PASSWORD_FILE="${TMP_ROOT}/secret" PBS_ENCRYPTION_PASSWORD=x
assert_rc 0 "exit 0"
assert_contains "$OUT" "PBS_PASSWORD=unset" "empty PBS_PASSWORD unset for the client"
assert_contains "$OUT" "PBS_PASSWORD_FILE=${TMP_ROOT}/secret" "PBS_PASSWORD_FILE preserved"

echo "=== API key secret file aliases to PBS_PASSWORD_FILE ==="
run_check PBS_API_KEY_SECRET_FILE="${TMP_ROOT}/api-secret" PBS_ENCRYPTION_PASSWORD=x
assert_rc 0 "exit 0"
assert_contains "$OUT" "PBS_PASSWORD=unset" "no plain password invented"
assert_contains "$OUT" "PBS_PASSWORD_FILE=${TMP_ROOT}/api-secret" "alias applied"

echo "=== API key secret wins over password file ==="
run_check PBS_API_KEY_SECRET=api PBS_PASSWORD_FILE="${TMP_ROOT}/secret" PBS_ENCRYPTION_PASSWORD=x
assert_rc 0 "exit 0"
assert_contains "$OUT" "PBS_PASSWORD=api" "API secret used as password"
assert_contains "$OUT" "PBS_PASSWORD_FILE=unset" "shadowed password file dropped"

echo "=== plain password wins over file, with warning ==="
run_check PBS_PASSWORD=plain PBS_PASSWORD_FILE="${TMP_ROOT}/missing" PBS_ENCRYPTION_PASSWORD=x
assert_rc 0 "exit 0 despite missing shadowed file"
assert_contains "$OUT" "only PBS_PASSWORD is used" "multiple sources warned"

echo "=== no password source fails ==="
run_check PBS_ENCRYPTION_PASSWORD=x
assert_rc nonzero "non-zero exit"
assert_contains "$OUT" "PBS_API_KEY_SECRET_FILE" "error names the alias variables"

echo "=== unreadable password file fails early ==="
run_check PBS_PASSWORD_FILE="${TMP_ROOT}/missing" PBS_ENCRYPTION_PASSWORD=x
assert_rc nonzero "non-zero exit"
assert_contains "$OUT" "is not readable" "error names the file problem"

echo "=== encryption password from file, empty plain variable does not shadow it ==="
run_check PBS_PASSWORD=x PBS_ENCRYPTION_PASSWORD= PBS_ENCRYPTION_PASSWORD_FILE="${TMP_ROOT}/encryption-secret"
assert_rc 0 "exit 0"
assert_contains "$OUT" "PBS_ENCRYPTION_PASSWORD=unset" "empty encryption password unset"
assert_contains "$OUT" "PBS_ENCRYPTION_PASSWORD_FILE=${TMP_ROOT}/encryption-secret" "encryption file preserved"

echo "=== unreadable encryption password file fails early ==="
run_check PBS_PASSWORD=x PBS_ENCRYPTION_PASSWORD_FILE="${TMP_ROOT}/missing"
assert_rc nonzero "non-zero exit"
assert_contains "$OUT" "PBS_ENCRYPTION_PASSWORD_FILE" "error names the variable"

echo "=== no encryption source warns but passes (first run) ==="
run_check PBS_PASSWORD=x
assert_rc 0 "exit 0"
assert_contains "$OUT" "no PBS_ENCRYPTION_PASSWORD source is set" "warning printed"

echo "=== encryption source with UNENCRYPTED=1 warns unused ==="
run_check PBS_PASSWORD=x UNENCRYPTED=1 PBS_ENCRYPTION_PASSWORD_FILE="${TMP_ROOT}/missing"
assert_rc 0 "exit 0, unused file not validated"
assert_contains "$OUT" "UNENCRYPTED=1, so it is unused" "warning printed"

echo "=== invalid FD fails, valid FD passes ==="
run_check PBS_PASSWORD_FD=999 PBS_ENCRYPTION_PASSWORD=x
assert_rc nonzero "invalid FD non-zero exit"
OUT="$(env -i PATH="$PATH" PBS_USER="backup@pbs" PBS_ENDPOINT="pbs.example.invalid" \
    PBS_DATASTORE="test-datastore" PBS_PASSWORD_FD=3 PBS_ENCRYPTION_PASSWORD=x \
    bash -c 'source "$1"' _ "$RUN_INCLUDE" 3<"${TMP_ROOT}/secret" 2>&1)"
RC=$?
assert_rc 0 "valid FD exit 0"

echo "=== CMD source passes without being executed here ==="
run_check PBS_PASSWORD_CMD="touch ${TMP_ROOT}/cmd-ran" PBS_ENCRYPTION_PASSWORD=x
assert_rc 0 "exit 0"
if [ ! -e "${TMP_ROOT}/cmd-ran" ]; then pass "command not executed by check script"; else fail "command not executed by check script"; fi
assert_not_contains "$OUT" "Warning" "single source, no warning"

echo "=== first-class backup variables are validated ==="
run_check PBS_PASSWORD_FILE="${TMP_ROOT}/secret" PBS_BACKUP_TYPE=server
assert_rc nonzero "invalid PBS_BACKUP_TYPE rejected"
assert_contains "$OUT" "PBS_BACKUP_TYPE" "error names PBS_BACKUP_TYPE"
run_check PBS_PASSWORD_FILE="${TMP_ROOT}/secret" PBS_CRYPT_MODE=signed
assert_rc nonzero "invalid PBS_CRYPT_MODE rejected"
run_check PBS_PASSWORD_FILE="${TMP_ROOT}/secret" PBS_BACKUP_DRY_RUN=yes
assert_rc nonzero "invalid PBS_BACKUP_DRY_RUN rejected"
run_check PBS_PASSWORD_FILE="${TMP_ROOT}/secret" PBS_BACKUP_RATE=fast
assert_rc nonzero "invalid PBS_BACKUP_RATE rejected"
run_check PBS_PASSWORD_FILE="${TMP_ROOT}/secret" PBS_BACKUP_ID=-bad
assert_rc nonzero "invalid PBS_BACKUP_ID rejected"
run_check PBS_PASSWORD_FILE="${TMP_ROOT}/secret" UNENCRYPTED=1 PBS_CRYPT_MODE=sign-only
assert_rc nonzero "crypt mode conflicts with UNENCRYPTED=1"
run_check PBS_PASSWORD_FILE="${TMP_ROOT}/secret" PBS_BACKUP_ID=myhost PBS_BACKUP_TYPE=host \
    PBS_CHANGE_DETECTION_MODE=metadata PBS_CRYPT_MODE=sign-only \
    PBS_BACKUP_RATE=10MiB PBS_BACKUP_BURST=20MiB PBS_BACKUP_DRY_RUN=0
assert_rc 0 "valid first-class variables accepted"

echo
if [ "$failures" -eq 0 ]; then
    echo "All setup_check secret source tests passed."
else
    echo "$failures test(s) failed."
    exit 1
fi
