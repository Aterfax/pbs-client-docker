#!/bin/bash

# Load the Cron validation functions.
script_dir=$(dirname "${BASH_SOURCE[0]}")

# shellcheck source=/dev/null
source "$script_dir/../s6-services/backup/hooks_include"
# shellcheck source=/dev/null
source "$script_dir/hooks-validation-functions"

create_tmp() {
    mktemp -d
}

cleanup_tmp() {
    rm -rf "$1"
}

print_test() {
    echo "Running: $1"
}


########################################
print_test "nonexistent directory returns success"

tmp=$(create_tmp)

set +e
run_hook_dir "$tmp/missing"
rc=$?
set -e

assert_equals 0 "$rc"

cleanup_tmp "$tmp"


########################################
print_test "empty directory runs successfully"

tmp=$(create_tmp)

set +e
run_hook_dir "$tmp"
rc=$?
set -e

assert_equals 0 "$rc"

cleanup_tmp "$tmp"


########################################
print_test "non executable files are skipped"

tmp=$(create_tmp)

cat > "$tmp/test.sh" <<EOF
#!/usr/bin/env bash
echo hello
EOF

output=$(run_hook_dir "$tmp")

assert_contains "$output" "skip (not executable)"

cleanup_tmp "$tmp"


########################################
print_test "non bash scripts are skipped"

tmp=$(create_tmp)

cat > "$tmp/test.sh" <<EOF
#!/bin/sh
echo hello
EOF

chmod +x "$tmp/test.sh"

output=$(run_hook_dir "$tmp")

assert_contains "$output" "skip (not bash)"

cleanup_tmp "$tmp"


########################################
print_test "bash hook executes successfully"

tmp=$(create_tmp)

cat > "$tmp/test.sh" <<EOF
#!/usr/bin/env bash
echo executed
EOF

chmod +x "$tmp/test.sh"

output=$(run_hook_dir "$tmp")

assert_contains "$output" "executed"
assert_contains "$output" "ok"

cleanup_tmp "$tmp"


########################################
print_test "failing hook returns its exit code to the caller"

tmp=$(create_tmp)

cat > "$tmp/fail.sh" <<EOF
#!/usr/bin/env bash
exit 1
EOF

chmod +x "$tmp/fail.sh"

set +e
run_hook_dir "$tmp"
rc=$?
set -e

assert_equals 1 "$rc"

cleanup_tmp "$tmp"


########################################
print_test "timeout is enforced"

tmp=$(create_tmp)

cat > "$tmp/sleep.sh" <<EOF
#!/usr/bin/env bash
sleep 5
EOF

chmod +x "$tmp/sleep.sh"

export HOOK_TIMEOUT=1

set +e
output=$(run_hook_dir "$tmp")
rc=$?
set -e
assert_equals 124 "$rc"

echo "$output"

assert_contains "$output" "Timed out"

cleanup_tmp "$tmp"


########################################
print_test "hooks execute in lexicographic order with mixed names"

tmp=$(create_tmp)

# Standard numeric-prefix hooks
for name in 000 010 110 111; do
    cat > "$tmp/${name}-myscript.sh" <<EOF
#!/usr/bin/env bash
echo $name
EOF
done

# Random other names
for name in alpha beta zeta 001x gamma; do
    cat > "$tmp/${name}.sh" <<EOF
#!/usr/bin/env bash
echo $name
EOF
done

chmod +x "$tmp/"*.sh

# Run hooks
output=$(run_hook_dir "$tmp")

# Extract only lines containing "[user-hooks] run"
executed=$(echo "$output" | grep '\[user-hooks\] run' | awk '{print $NF}')

echo "$executed"

# Convert to basenames without .sh
readarray -t executed_array <<< "$executed"
for i in "${!executed_array[@]}"; do
    executed_array[$i]=$(basename "${executed_array[$i]%.sh}")
done

# Expected lexicographic order (full names, ASCII)
expected_order=(000-myscript 001x 010-myscript 110-myscript 111-myscript alpha beta gamma zeta)

# Compare arrays
for i in "${!expected_order[@]}"; do
    if [[ "${executed_array[$i]}" != "${expected_order[$i]}" ]]; then
        echo "ASSERT FAIL at position $i: expected '${expected_order[$i]}', got '${executed_array[$i]}'"
        cleanup_tmp "$tmp"
        exit 1
    fi
done
echo "Test passed!"
echo

cleanup_tmp "$tmp"

########################################
print_test "filenames with spaces work"

tmp=$(create_tmp)

cat > "$tmp/test hook.sh" <<EOF
#!/usr/bin/env bash
echo spaced
EOF

chmod +x "$tmp/test hook.sh"

output=$(run_hook_dir "$tmp")

assert_contains "$output" "spaced"

cleanup_tmp "$tmp"


########################################

print_test "directories inside hookdir are ignored"

tmp=$(create_tmp)

mkdir "$tmp/subdir"

set +e
run_hook_dir "$tmp"
rc=$?
set -e

assert_equals 0 "$rc"

cleanup_tmp "$tmp"

########################################

print_test "partial final line is not glued to the exit status line"

tmp=$(create_tmp)

cat > "$tmp/partial.sh" <<EOF
#!/usr/bin/env bash
printf 'no trailing newline'
EOF

chmod +x "$tmp/partial.sh"
export HOOK_TIMEOUT=10

output=$(run_hook_dir "$tmp")

# The partial line gets its own prefixed line, and the exit status
# starts a fresh line rather than following it on the same one.
assert_contains "$output" "^\[user-hooks\]\[$tmp/partial.sh\] no trailing newline$"
assert_contains "$output" "^\[user-hooks\]\[$tmp/partial.sh\] Exited status 0$"

cleanup_tmp "$tmp"

########################################

print_test "stderr is prefixed and whitespace and backslashes survive"

tmp=$(create_tmp)

cat > "$tmp/messy.sh" <<'EOF'
#!/usr/bin/env bash
printf '  indented \\path  \n'
printf 'to stderr\n' >&2
printf '\n'
EOF

chmod +x "$tmp/messy.sh"

output=$(run_hook_dir "$tmp")

assert_contains "$output" "^\[user-hooks\]\[$tmp/messy.sh\]   indented \\\\path  $"
assert_contains "$output" "^\[user-hooks\]\[$tmp/messy.sh\] to stderr$"
assert_contains "$output" "^\[user-hooks\]\[$tmp/messy.sh\] $"

cleanup_tmp "$tmp"

########################################

print_test "hook output is emitted live, not block-buffered"

tmp=$(create_tmp)

cat > "$tmp/slow.sh" <<EOF
#!/usr/bin/env bash
echo first line
sleep 3
echo second line
EOF

chmod +x "$tmp/slow.sh"

run_hook_dir "$tmp" > "$tmp/out.log" &
runner=$!

# The first line must appear while the hook is still sleeping.
live=0
for _ in $(seq 1 20); do
    if grep -q "first line" "$tmp/out.log" 2>/dev/null; then
        live=1
        break
    fi
    sleep 0.1
done

wait "$runner"

assert_equals 1 "$live"
assert_contains "$(cat "$tmp/out.log")" "second line"

cleanup_tmp "$tmp"

########################################

echo "All hook validation tests passed"