#!/bin/bash
# Regression tests for send-webhook-notification and test-notification
# using a stub curl that records the config file and payload it was
# given. The contract: default JSON payload, template expansion with
# JSON escaping, auth header passed but never logged, URL never in
# argv or logs, delivery failure reported by exit code.

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SEND_WEBHOOK="${script_dir}/../helper_scripts/send-webhook-notification"
TEST_NOTIFICATION="${script_dir}/../helper_scripts/test-notification"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

cat > "${TMP_ROOT}/curl" <<'EOF'
#!/bin/bash
echo "ARGV:$*" >> "$STUB_WEBHOOK_ARGV_LOG"
while [ $# -gt 0 ]; do
    if [ "$1" = "-K" ]; then cat "$2" >> "$STUB_WEBHOOK_CONFIG_LOG"; fi
    shift
done
cat >> "$STUB_WEBHOOK_PAYLOAD_LOG"
exit "${STUB_CURL_EXIT:-0}"
EOF
chmod +x "${TMP_ROOT}/curl"

failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
assert_eq() { if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (expected '$1', got '$2')"; fi; }
assert_contains() { case "$1" in *"$2"*) pass "$3" ;; *) fail "$3 ('$2' not in: $1)" ;; esac; }
assert_not_contains() { case "$1" in *"$2"*) fail "$3 ('$2' unexpectedly in: $1)" ;; *) pass "$3" ;; esac; }

setup_case() {
    CASE_DIR="${TMP_ROOT}/$1"; mkdir -p "$CASE_DIR"
    export STUB_WEBHOOK_ARGV_LOG="${CASE_DIR}/argv.log"
    export STUB_WEBHOOK_CONFIG_LOG="${CASE_DIR}/config.log"
    export STUB_WEBHOOK_PAYLOAD_LOG="${CASE_DIR}/payload.log"
    export PBS_CLIENT_CURL="${TMP_ROOT}/curl"
    export WEBHOOK_URL="https://hooks.example.invalid/secret-token-path"
    export PBS_DATASTORE="store1" PBS_NAMESPACE="ns1"
    export PBS_BACKUP_DURATION_SECONDS="42"
    unset WEBHOOK_TEMPLATE WEBHOOK_CONTENT_TYPE WEBHOOK_AUTH_HEADER \
        WEBHOOK_TIMEOUT_SECONDS STUB_CURL_EXIT
}

run_webhook() { OUT="$(bash "$SEND_WEBHOOK" "$@" 2>&1)"; RC=$?; }

echo "=== help and argument validation ==="
setup_case help
run_webhook --help; assert_eq 0 "$RC" "--help exits 0"
assert_contains "$OUT" "WEBHOOK_TEMPLATE" "help documents template"
[ ! -e "$STUB_WEBHOOK_PAYLOAD_LOG" ] && pass "--help sends nothing" || fail "--help sends nothing"
run_webhook MAYBE; assert_eq 2 "$RC" "invalid status exits 2"
run_webhook; assert_eq 2 "$RC" "missing status exits 2"
run_webhook SUCCESS EXTRA; assert_eq 2 "$RC" "extra argument exits 2"

echo "=== unconfigured exits 0 doing nothing ==="
setup_case unconfigured
unset WEBHOOK_URL
run_webhook FAILURE; assert_eq 0 "$RC" "no WEBHOOK_URL exits 0"
[ ! -e "$STUB_WEBHOOK_PAYLOAD_LOG" ] && pass "nothing sent when unconfigured" || fail "nothing sent when unconfigured"

echo "=== default JSON payload ==="
setup_case default
run_webhook SUCCESS; assert_eq 0 "$RC" "success webhook exits 0"
payload="$(cat "$STUB_WEBHOOK_PAYLOAD_LOG")"
assert_contains "$payload" '"status":"SUCCESS"' "payload status"
assert_contains "$payload" '"datastore":"store1"' "payload datastore"
assert_contains "$payload" '"namespace":"ns1"' "payload namespace"
assert_contains "$payload" '"duration_seconds":42' "payload duration"
assert_contains "$(cat "$STUB_WEBHOOK_CONFIG_LOG")" 'Content-Type: application/json' "default content type json"
assert_not_contains "$(cat "$STUB_WEBHOOK_ARGV_LOG")" "secret-token-path" "URL not in curl argv"
assert_not_contains "$OUT" "secret-token-path" "URL not logged"

echo "=== template expansion, plain and JSON ==="
setup_case template
export WEBHOOK_TEMPLATE='{status} {hostname} {datastore}/{namespace} {duration_seconds}s {message}'
run_webhook FAILURE; assert_eq 0 "$RC" "template webhook exits 0"
payload="$(cat "$STUB_WEBHOOK_PAYLOAD_LOG")"
assert_contains "$payload" "FAILURE" "template status expanded"
assert_contains "$payload" "store1/ns1" "template datastore/namespace expanded"
assert_contains "$payload" "42s" "template duration expanded"
assert_contains "$(cat "$STUB_WEBHOOK_CONFIG_LOG")" 'Content-Type: text/plain' "template defaults to text/plain"

setup_case template-json
export WEBHOOK_TEMPLATE='{"text":"{message}"}'
export WEBHOOK_CONTENT_TYPE="application/json"
export PBS_DATASTORE='sto"re'
run_webhook SUCCESS
payload="$(cat "$STUB_WEBHOOK_PAYLOAD_LOG")"
assert_contains "$payload" 'sto\"re' "JSON template values escaped"

echo "=== auth header passed, never logged ==="
setup_case auth
export WEBHOOK_AUTH_HEADER="Authorization: Bearer topsecret"
run_webhook SUCCESS; assert_eq 0 "$RC" "auth webhook exits 0"
assert_contains "$(cat "$STUB_WEBHOOK_CONFIG_LOG")" "Authorization: Bearer topsecret" "auth header in curl config"
assert_not_contains "$(cat "$STUB_WEBHOOK_ARGV_LOG")" "topsecret" "auth header not in curl argv"
assert_not_contains "$OUT" "topsecret" "auth header not logged"

echo "=== delivery failure reported, secrets still not logged ==="
setup_case down
export STUB_CURL_EXIT=7
export WEBHOOK_AUTH_HEADER="Authorization: Bearer topsecret"
run_webhook FAILURE
assert_eq 7 "$RC" "curl failure propagated"
assert_not_contains "$OUT" "secret-token-path" "URL not logged on failure"
assert_not_contains "$OUT" "topsecret" "auth header not logged on failure"

echo "=== invalid configuration rejected ==="
setup_case badurl
export WEBHOOK_URL="ftp://example.invalid/hook"
run_webhook SUCCESS; assert_eq 1 "$RC" "non-http URL rejected"
setup_case badtimeout
export WEBHOOK_TIMEOUT_SECONDS="soon"
run_webhook SUCCESS; assert_eq 1 "$RC" "non-numeric timeout rejected"

echo "=== test-notification ==="
setup_case testnote
OUT="$(bash "$TEST_NOTIFICATION" 2>&1)"; RC=$?
assert_eq 0 "$RC" "test-notification exits 0"
assert_contains "$(cat "$STUB_WEBHOOK_PAYLOAD_LOG")" '"status":"TEST"' "test payload status TEST"
setup_case testnote-unconfigured
unset WEBHOOK_URL
OUT="$(bash "$TEST_NOTIFICATION" 2>&1)"; RC=$?
assert_eq 1 "$RC" "test-notification without WEBHOOK_URL exits 1"
OUT="$(bash "$TEST_NOTIFICATION" --help 2>&1)"; RC=$?
assert_eq 0 "$RC" "test-notification --help exits 0"

echo
if [ "$failures" -eq 0 ]; then echo "All webhook tests passed."; else echo "$failures webhook test(s) FAILED."; fi
exit "$failures"
