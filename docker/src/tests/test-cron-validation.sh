#!/bin/bash
# Tests for validate_cron_expression in cron-validation-functions.
#
# The validator must accept exactly what the container's Debian cron
# accepts. Quartz syntax (?, L, #, year fields, @every) and
# out-of-range values used to pass validation and then be silently
# ignored by cron, meaning no backups and no error; @midnight used to
# be rejected although cron accepts it.

script_dir=$(dirname "${BASH_SOURCE[0]}")
# shellcheck source=/dev/null
source "$script_dir/../helper_scripts/cron-validation-functions"

failures=0
assert_valid_cron() {
    if validate_cron_expression "$1"; then
        echo "PASS: '$1' is a valid cron expression."
    else
        echo "FAIL: '$1' is expected to be a valid cron expression but is not."
        failures=$((failures + 1))
    fi
}

assert_invalid_cron() {
    if ! validate_cron_expression "$1"; then
        echo "PASS: '$1' is an invalid cron expression."
    else
        echo "FAIL: '$1' is expected to be an invalid cron expression but is not."
        failures=$((failures + 1))
    fi
}

# Nicknames Debian cron accepts.
assert_valid_cron "@annually"
assert_valid_cron "@yearly"
assert_valid_cron "@monthly"
assert_valid_cron "@weekly"
assert_valid_cron "@daily"
assert_valid_cron "@midnight"
assert_valid_cron "@hourly"
assert_valid_cron "@reboot"

# Five-field expressions: steps, ranges, lists and names.
assert_valid_cron "0 */4 * * *"
assert_valid_cron "*/5 * * * *"
assert_valid_cron "* */5 * * *"
assert_valid_cron "*/5 */5 * * *"
assert_valid_cron "0 0 * * *"
assert_valid_cron "59 23 31 12 7"
assert_valid_cron "0 9-17 * * MON-FRI"
assert_valid_cron "0 9-17/2 * * mon-fri"
assert_valid_cron "0,15,30,45 * * * *"
assert_valid_cron "0 0 1 JAN *"
assert_valid_cron "0 0 * jan,dec SUN"
assert_valid_cron "08 09 * * *"
assert_valid_cron "0 0 * * 0"
assert_valid_cron "0 0 * * 5-7"
assert_valid_cron "  0   */4  *  *  *  "
# Verified against the Debian cron in the built image: reversed
# ranges wrap, and very large steps are accepted.
assert_valid_cron "0 0 * * FRI-SUN"
assert_valid_cron "0 0 * * FRI-MON"
assert_valid_cron "0 17-9 * * *"
assert_valid_cron "5-1 * * * *"
assert_valid_cron "*/9999999999 * * * *"

# Quartz and other syntax Debian cron does not accept. These used to
# pass validation and then be silently ignored by cron.
assert_invalid_cron "0 0 12 * * ?"
assert_invalid_cron "0 15 10 ? * *"
assert_invalid_cron "0 15 10 ? * MON-FRI"
assert_invalid_cron "0 15 10 ? * 6L"
assert_invalid_cron "0 15 10 ? * 6L 2022-2024"
assert_invalid_cron "0 15 10 ? * 6#3"
assert_invalid_cron "0 11 11 11 11 ?"
assert_invalid_cron "@every 5m"
assert_invalid_cron "0 0 L * *"

# Out-of-range values, wrong field counts and malformed fields.
assert_invalid_cron "99 99 99 99 99"
assert_invalid_cron "60 * * * *"
assert_invalid_cron "* 24 * * *"
assert_invalid_cron "* * 0 * *"
assert_invalid_cron "* * 32 * *"
assert_invalid_cron "* * * 13 *"
assert_invalid_cron "* * * * 8"
assert_invalid_cron "* * * *"
assert_invalid_cron "* * * * * *"
assert_invalid_cron ""
assert_invalid_cron "invalid expression"
assert_invalid_cron "@invalid"
assert_invalid_cron "@daily extra"
assert_invalid_cron "*/0 * * * *"
assert_invalid_cron "2/5 * * * *"
assert_invalid_cron "0,,15 * * * *"
assert_invalid_cron "0, * * * *"
assert_invalid_cron ",0 * * * *"
assert_invalid_cron "JAN * * * *"
assert_invalid_cron "* * * JANUARY *"
assert_invalid_cron "* * * * FUNDAY"
assert_invalid_cron "-1 * * * *"
assert_invalid_cron "0 0 * * MON-FUNDAY"
assert_invalid_cron $'0 0 * * *\n0 0 * * * root evil'

echo
if [ "$failures" -eq 0 ]; then
    echo "All cron validation tests passed"
    exit 0
else
    echo "${failures} cron validation test assertion(s) failed"
    exit 1
fi
