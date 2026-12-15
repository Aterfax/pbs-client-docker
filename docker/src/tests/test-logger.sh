#!/bin/bash
# Tests for the shared logger function sourced by the s6 services.
# Covers the "[prefix] timestamp" format, stderr going through the logger
# rather than bypassing it, exit-code propagation, live (unbuffered)
# emission for long-running services, and that every service which used
# to carry its own copy of the logger now sources the shared one.

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOGGER="${script_dir}/../helper_scripts/logger_function"
SERVICES_DIR="${script_dir}/../s6-services"
DOCKER_DIR="${script_dir}/../.."

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

failures=0

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }

assert_eq() { # expected actual description
    if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (expected '$1', got '$2')"; fi
}

assert_matches() { # extended-regex file description
    if grep -qE -- "$1" "$2"; then pass "$3"; else fail "$3 ('$1' not in $2)"; fi
}

assert_contains() { # fixed-string file description
    if grep -qF -- "$1" "$2"; then pass "$3"; else fail "$3 ('$1' not in $2)"; fi
}

assert_not_contains() { # fixed-string file description
    if grep -qF -- "$1" "$2"; then fail "$3 ('$1' unexpectedly in $2)"; else pass "$3"; fi
}

# The logger runs in a process substitution, so output can land slightly
# after the script exits. Poll for the expected line instead of sleeping
# a fixed amount. $1 = file, $2 = fixed string, $3 = attempts of 0.1s.
wait_for() {
    local attempts="${3:-50}"
    while [ "$attempts" -gt 0 ]; do
        if grep -qF -- "$2" "$1" 2>/dev/null; then
            return 0
        fi
        attempts=$((attempts - 1))
        sleep 0.1
    done
    return 1
}

timestamp_re='[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}'

echo "=== stdout and stderr are prefixed, exit code propagates ==="
OUT="${TMP_ROOT}/both.out"
ERR="${TMP_ROOT}/both.err"
bash -c '
    log_prefix="svc"
    source "$1"
    echo "hello stdout"
    echo "hello stderr" >&2
    printf "partial tail"
    exit 7
' _ "$LOGGER" > "$OUT" 2> "$ERR"
rc=$?
wait_for "$OUT" "partial tail"
assert_eq "7" "$rc" "exit code propagates through the logger"
assert_eq "" "$(cat "$ERR")" "stderr does not bypass the logger"
assert_matches "^\[svc\] ${timestamp_re} hello stdout\$" "$OUT" "stdout line has prefix and timestamp"
assert_matches "^\[svc\] ${timestamp_re} hello stderr\$" "$OUT" "stderr line has prefix and timestamp"
assert_matches "^\[svc\] ${timestamp_re} partial tail\$" "$OUT" "final line without newline is kept"
assert_eq "3" "$(wc -l < "$OUT" | tr -d ' ')" "exactly three lines logged"
stdout_line="$(grep -n 'hello stdout' "$OUT" | cut -d: -f1)"
stderr_line="$(grep -n 'hello stderr' "$OUT" | cut -d: -f1)"
if [ "$stdout_line" -lt "$stderr_line" ]; then
    pass "stdout/stderr order is preserved"
else
    fail "stdout/stderr order is preserved (stdout line $stdout_line, stderr line $stderr_line)"
fi

echo "=== unset log_prefix defaults to unknown, content is preserved ==="
OUT="${TMP_ROOT}/unknown.out"
bash -c '
    unset log_prefix
    source "$1"
    echo ""
    printf "  indented \\path\n"
    echo "-n not a flag"
' _ "$LOGGER" > "$OUT" 2>&1
wait_for "$OUT" "not a flag"
assert_matches "^\[unknown\] ${timestamp_re} \$" "$OUT" "empty line logged with unknown prefix"
assert_contains "  indented \\path" "$OUT" "leading whitespace and backslashes preserved"
assert_contains "-n not a flag" "$OUT" "line starting with -n is not eaten as an echo flag"

echo "=== lines are emitted live, not block-buffered ==="
OUT="${TMP_ROOT}/live.out"
bash -c '
    log_prefix="live"
    source "$1"
    echo "live line"
    sleep 3
' _ "$LOGGER" > "$OUT" 2>&1 &
live_pid=$!
if wait_for "$OUT" "live line" 10 && kill -0 "$live_pid" 2>/dev/null; then
    pass "line appears before the process exits"
else
    fail "line appears before the process exits"
fi
kill "$live_pid" 2>/dev/null
wait "$live_pid" 2>/dev/null

echo "=== services source the shared logger, no local copies remain ==="
# service:log_prefix, preserving the prefixes the copies used before.
for spec in \
    "backup:backup" \
    "cron-backup:cron-backup" \
    "env-test:env-test" \
    "key_setup:key_setup" \
    "nullmailer-configure:mailer-configuration" \
    "setup_check:setup_check"; do
    service="${spec%%:*}"
    prefix="${spec#*:}"
    run_script="${SERVICES_DIR}/${service}/run"
    assert_contains "log_prefix=\"${prefix}\"" "$run_script" "${service} sets log_prefix=${prefix}"
    # shellcheck disable=SC2016 # the literal source line is the assertion
    assert_contains 'source "${PBS_CLIENT_LOGGER_FUNCTION:-/usr/local/sbin/logger_function}"' \
        "$run_script" "${service} sources the shared logger"
    assert_not_contains "output_to_log()" "$run_script" "${service} has no local logger copy"
    assert_not_contains "exec > >(" "$run_script" "${service} has no local log redirect"
done

# nullmailer-service deliberately silences nullmailer-send; it must not
# gain a logger that surfaces that noise.
assert_not_contains "logger_function" "${SERVICES_DIR}/nullmailer-service/run" \
    "nullmailer-service stays logger-free"

echo "=== logger ships in both images via helper_scripts ==="
assert_contains "COPY ./src/helper_scripts/* /usr/local/sbin/" "${DOCKER_DIR}/Dockerfile" \
    "amd64 image copies helper_scripts to /usr/local/sbin"
assert_contains "COPY ./src/helper_scripts/* /usr/local/sbin/" "${DOCKER_DIR}/Dockerfile.arm64" \
    "arm64 image copies helper_scripts to /usr/local/sbin"

echo
if [ "$failures" -eq 0 ]; then
    echo "All logger tests passed."
else
    echo "${failures} logger test(s) failed."
fi
exit "$failures"
