#!/bin/bash
# Tests for the user-facing helper scripts (backupnow, lastbackup,
# list-all-backups, list-all-backup-files, list-backup-files,
# restore-backup, send-mail-notification, pbs-helpers) and the
# internal libraries, using a stub proxmox-backup-client that serves
# canned snapshot JSON and records its argv, plus stub hostname and
# mail binaries.
#
# Covers issue #1 (-h/--help and descriptions, with no side effects)
# and the defects found while testing the helpers end to end:
# confirmations passing on EOF or "no", octal menu selections,
# same-timestamp snapshots merging, hostname filtering hiding other
# backups, client failures looking like empty listings, broken size
# formatting, word-splitting of namespaces/targets, and restore
# targets being limited to existing /backups subdirectories.

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPERS_DIR="${script_dir}/../helper_scripts"
README="${script_dir}/../../../README.md"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

STUB_BIN="${TMP_ROOT}/bin"
mkdir -p "$STUB_BIN"

cat > "${STUB_BIN}/proxmox-backup-client" <<'EOF'
#!/bin/bash
{
    echo "CALL"
    printf 'ARG:%s\n' "$@"
} >> "$STUB_CLIENT_LOG"
if [ "$1 $2" = "snapshot list" ]; then
    [ -n "${STUB_LIST_STDERR:-}" ] && echo "$STUB_LIST_STDERR" >&2
    cat "$STUB_SNAPSHOTS_FILE"
    exit "${STUB_LIST_EXIT:-0}"
fi
if [ "$1" = "restore" ]; then
    echo "stub restore output"
    exit "${STUB_RESTORE_EXIT:-0}"
fi
echo "stub client: unexpected command $*" >&2
exit 99
EOF

cat > "${STUB_BIN}/hostname" <<'EOF'
#!/bin/bash
echo "${STUB_HOSTNAME:-pbs-client}"
EOF

cat > "${STUB_BIN}/mail" <<'EOF'
#!/bin/bash
{
    echo "CALL"
    printf 'ARG:%s\n' "$@"
    echo "BODY:"
    cat
} >> "$STUB_MAIL_LOG"
exit "${STUB_MAIL_EXIT:-0}"
EOF

chmod +x "${STUB_BIN}/proxmox-backup-client" "${STUB_BIN}/hostname" "${STUB_BIN}/mail"

# Stub for setup_check/run_include: sets the repository like the real
# one and prints a warning, which helpers must keep off stdout.
SETUP_INCLUDE="${TMP_ROOT}/setup_include"
cat > "$SETUP_INCLUDE" <<'EOF'
export PBS_REPOSITORY="backup@pbs@pbs.example.invalid:test-datastore"
echo "stub setup warning"
EOF

# Default snapshot fixture, deliberately not in chronological order.
# host/pbs-client and vm/pbs-client share a timestamp; old-host is a
# different backup ID; the newest pbs-client snapshot has no files.
SNAPSHOTS="${TMP_ROOT}/snapshots.json"
cat > "$SNAPSHOTS" <<'EOF'
[
 {"backup-type":"host","backup-id":"pbs-client","backup-time":1767398400,"size":0,"files":[]},
 {"backup-type":"host","backup-id":"old-host","backup-time":1767312000,"size":5368709120,
  "files":[{"filename":"backups-data.pxar.didx","size":100},
           {"filename":"weird: name.pxar.didx","size":100}]},
 {"backup-type":"vm","backup-id":"pbs-client","backup-time":1767225600,"size":2048,
  "files":[{"filename":"drive.img.fidx","size":2048}]},
 {"backup-type":"host","backup-id":"pbs-client","backup-time":1767225600,"size":1048576,
  "protected":true,"verification":{"state":"ok"},
  "files":[{"filename":"backups-data.pxar.didx","size":1000},
           {"filename":"catalog.pcat1.didx","size":10},
           {"filename":"index.json.blob","size":5},
           {"filename":"rsa-encrypted.key.blob","size":7}]}
]
EOF

# Twelve snapshots for one host, for menu selections 08, 09 and 010.
SNAPSHOTS_MANY="${TMP_ROOT}/snapshots-many.json"
{
    echo "["
    for i in $(seq 0 11); do
        comma=","
        [ "$i" -eq 11 ] && comma=""
        echo "{\"backup-type\":\"host\",\"backup-id\":\"pbs-client\",\"backup-time\":$((1767225600 + i * 3600)),\"size\":1024,\"files\":[{\"filename\":\"backups-data.pxar.didx\",\"size\":10}]}$comma"
    done
    echo "]"
} > "$SNAPSHOTS_MANY"

failures=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }

assert_eq() { # expected actual description
    if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (expected '$1', got '$2')"; fi
}

assert_contains() { # file fixed-string description
    if [ -f "$1" ] && grep -qF -- "$2" "$1"; then
        pass "$3"
    else
        fail "$3 ('$2' not found in $1)"
    fi
}

assert_not_contains() { # file fixed-string description
    if [ -f "$1" ] && grep -qF -- "$2" "$1"; then
        fail "$3 ('$2' unexpectedly found in $1)"
    else
        pass "$3"
    fi
}

assert_empty() { # file description
    if [ ! -s "$1" ]; then pass "$2"; else fail "$2 ($1 is not empty)"; fi
}

# Fresh case directory and a clean helper environment. Sets CASE_DIR,
# BACKUPS, CLIENT_LOG, MAIL_LOG, OUT, ERR, INPUT.
setup_case() {
    CASE_DIR="${TMP_ROOT}/$1"
    BACKUPS="${CASE_DIR}/backups"
    CLIENT_LOG="${CASE_DIR}/client.log"
    MAIL_LOG="${CASE_DIR}/mail.log"
    OUT="${CASE_DIR}/out.log"
    ERR="${CASE_DIR}/err.log"
    INPUT=""
    mkdir -p "$BACKUPS/data1"
    export PATH="${STUB_BIN}:/usr/bin:/bin"
    export PBS_CLIENT_SETUP_CHECK_INCLUDE="$SETUP_INCLUDE"
    export PBS_CLIENT_BACKUPS_DIR="$BACKUPS"
    export PBS_CLIENT_ATTEMPT_FILE="${CASE_DIR}/attempted"
    export PBS_CLIENT_LAST_SUCCESS_FILE="${CASE_DIR}/lastrun"
    export PBS_CLIENT_NULLMAILER_TRIGGER="${CASE_DIR}/trigger"
    export STUB_CLIENT_LOG="$CLIENT_LOG"
    export STUB_MAIL_LOG="$MAIL_LOG"
    export STUB_SNAPSHOTS_FILE="$SNAPSHOTS"
    export STUB_HOSTNAME="pbs-client"
    export STUB_LIST_EXIT="0"
    export STUB_LIST_STDERR=""
    export STUB_RESTORE_EXIT="0"
    export STUB_MAIL_EXIT="0"
    export PBS_DATASTORE_NS="test"
    export PBS_DATASTORE="test-datastore"
    export PBS_RESTORE_CMD_APPEND_EXTRA_OPTS=""
    unset PBS_NAMESPACE PBS_CLIENT_HELPER_COMMON PBS_CLIENT_RUN_INCLUDE PBS_BACKUP_ID
    unset SMTP_HOST SMTP_FROM SMTP_TO
}

# Run a helper with $INPUT on stdin. Sets RC.
run_helper() {
    printf '%s' "$INPUT" | bash "${HELPERS_DIR}/$1" "${@:2}" > "$OUT" 2> "$ERR"
    RC=$?
}

echo "=== --help and unknown arguments have no side effects (issue #1) ==="
for helper in backupnow lastbackup list-all-backups list-all-backup-files \
        list-backup-files restore-backup send-mail-notification pbs-helpers; do
    setup_case "help-$helper"
    run_helper "$helper" --help
    assert_eq "0" "$RC" "$helper --help exits 0"
    assert_contains "$OUT" "Usage: $helper" "$helper --help prints usage"
    assert_empty "$CLIENT_LOG" "$helper --help does not contact PBS"
    assert_empty "$MAIL_LOG" "$helper --help does not send mail"
    if [ -e "$PBS_CLIENT_ATTEMPT_FILE" ]; then
        fail "$helper --help does not touch the backup attempt marker"
    else
        pass "$helper --help does not touch the backup attempt marker"
    fi
    run_helper "$helper" -h
    assert_eq "0" "$RC" "$helper -h exits 0"
done

setup_case unknown-args
run_helper backupnow --bogus
assert_eq "2" "$RC" "backupnow --bogus exits 2"
assert_contains "$ERR" "Usage: backupnow" "backupnow --bogus prints usage to stderr"
if [ -e "$PBS_CLIENT_ATTEMPT_FILE" ]; then
    fail "backupnow --bogus does not start a backup"
else
    pass "backupnow --bogus does not start a backup"
fi
run_helper list-all-backups --bogus
assert_eq "2" "$RC" "list-all-backups --bogus exits 2"
assert_empty "$CLIENT_LOG" "list-all-backups --bogus does not contact PBS"
run_helper restore-backup --bogus
assert_eq "2" "$RC" "restore-backup --bogus exits 2"
assert_empty "$CLIENT_LOG" "restore-backup --bogus does not contact PBS"
run_helper lastbackup extra
assert_eq "2" "$RC" "lastbackup with an argument exits 2"
run_helper list-all-backups --all --backup-id other
assert_eq "2" "$RC" "--all with --backup-id is a usage error"
assert_empty "$CLIENT_LOG" "--all with --backup-id does not contact PBS"
run_helper list-all-backups --backup-id
assert_eq "2" "$RC" "--backup-id without a value is a usage error"
run_helper list-all-backups --ns --repository
assert_eq "2" "$RC" "--ns with an option-like value is a usage error"
assert_empty "$CLIENT_LOG" "option-like --ns value does not contact PBS"

echo "=== pbs-helpers index ==="
setup_case pbs-helpers
run_helper pbs-helpers
assert_eq "0" "$RC" "pbs-helpers exits 0"
for helper in backupnow lastbackup list-all-backups list-all-backup-files \
        list-backup-files restore-backup pbs-helpers send-mail-notification \
        helper-common-functions logger_function cron-validation-functions; do
    assert_contains "$OUT" "$helper" "pbs-helpers lists $helper"
done
# Every shipped helper file must be discoverable from the index and
# documented in the README, so a new helper cannot go undocumented.
for path in "${HELPERS_DIR}"/*; do
    name="$(basename "$path")"
    assert_contains "$OUT" "$name" "pbs-helpers mentions shipped file $name"
    assert_contains "$README" "$name" "README mentions shipped file $name"
done
run_helper pbs-helpers restore-backup
assert_eq "0" "$RC" "pbs-helpers restore-backup exits 0"
assert_contains "$OUT" "Usage: restore-backup" "pbs-helpers restore-backup shows its help"
assert_empty "$CLIENT_LOG" "pbs-helpers restore-backup does not contact PBS"
run_helper pbs-helpers no-such-helper
assert_eq "2" "$RC" "pbs-helpers with an unknown helper exits 2"
run_helper pbs-helpers backupnow extra
assert_eq "2" "$RC" "pbs-helpers with two arguments exits 2"

echo "=== internal libraries describe themselves when run directly ==="
for lib in helper-common-functions logger_function cron-validation-functions; do
    setup_case "lib-$lib"
    run_helper "$lib" --help
    assert_eq "0" "$RC" "$lib --help exits 0"
    assert_contains "$OUT" "internal library" "$lib --help says it is a library"
    run_helper "$lib"
    assert_eq "2" "$RC" "$lib with no arguments exits 2"
done
# Sourcing a library must not interpret the caller's argv as help.
setup_case lib-source
if bash -c 'f="$1"; set -- --help; source "$f"; type pbs_helper_fetch_snapshots >/dev/null' \
        _ "${HELPERS_DIR}/helper-common-functions" > "$OUT" 2> "$ERR"; then
    pass "sourcing helper-common-functions with --help in argv does not exit"
else
    fail "sourcing helper-common-functions with --help in argv does not exit"
fi
if bash -c 'f="$1"; set -- -h; source "$f"; validate_cron_expression "0 */4 * * *"' \
        _ "${HELPERS_DIR}/cron-validation-functions" > "$OUT" 2> "$ERR"; then
    pass "sourcing cron-validation-functions with -h in argv does not exit"
else
    fail "sourcing cron-validation-functions with -h in argv does not exit"
fi

echo "=== list-all-backups filtering, sorting and sizes ==="
setup_case list-default
run_helper list-all-backups
assert_eq "0" "$RC" "list-all-backups exits 0"
assert_eq "host/pbs-client/2026-01-01T00:00:00Z  1.00 MiB  protected  verify:ok
vm/pbs-client/2026-01-01T00:00:00Z  2.00 KiB
host/pbs-client/2026-01-03T00:00:00Z  0 B" "$(cat "$OUT")" \
    "default listing is this hostname only, chronological, sizes formatted"
assert_contains "$ERR" "stub setup warning" "setup warnings go to stderr"
assert_not_contains "$OUT" "stub setup warning" "setup warnings stay off stdout"
assert_contains "$CLIENT_LOG" "ARG:snapshot" "client called for snapshot list"
assert_contains "$CLIENT_LOG" "ARG:--ns=test" "namespace passed as a single --ns=VALUE argument"

setup_case list-all
run_helper list-all-backups --all
assert_contains "$OUT" "host/old-host/2026-01-02T00:00:00Z  5.00 GiB" \
    "--all shows other backup IDs with scaled sizes"
assert_eq "host/pbs-client/2026-01-01T00:00:00Z" "$(head -1 "$OUT" | cut -d' ' -f1)" \
    "--all listing starts with the oldest snapshot"
assert_eq "host/pbs-client/2026-01-03T00:00:00Z" "$(tail -1 "$OUT" | cut -d' ' -f1)" \
    "--all listing ends with the newest snapshot"

setup_case list-backup-id
run_helper list-all-backups --backup-id old-host
assert_eq "host/old-host/2026-01-02T00:00:00Z  5.00 GiB" "$(cat "$OUT")" \
    "--backup-id shows only that backup ID"
run_helper list-all-backups --backup-id=old-host
assert_eq "host/old-host/2026-01-02T00:00:00Z  5.00 GiB" "$(cat "$OUT")" \
    "--backup-id=ID form works"

setup_case list-ns
run_helper list-all-backups --ns other-ns
assert_contains "$CLIENT_LOG" "ARG:--ns=other-ns" "--ns overrides PBS_DATASTORE_NS"
: > "$CLIENT_LOG"
run_helper list-all-backups --ns ''
assert_not_contains "$CLIENT_LOG" "ARG:--ns=" "--ns '' means the root namespace"
: > "$CLIENT_LOG"
export PBS_DATASTORE_NS=""
export PBS_NAMESPACE="env-ns"
run_helper list-all-backups
assert_contains "$CLIENT_LOG" "ARG:--ns=env-ns" "PBS_NAMESPACE is honoured as a fallback"
: > "$CLIENT_LOG"
run_helper list-all-backups --ns ''
assert_not_contains "$CLIENT_LOG" "ARG:--ns=" "--ns '' overrides PBS_NAMESPACE too"
unset PBS_NAMESPACE

setup_case list-empty
run_helper list-all-backups --backup-id nobody
assert_eq "0" "$RC" "no matching backups still exits 0"
assert_empty "$OUT" "no matching backups prints nothing on stdout"
assert_contains "$ERR" "No backups found for backup ID 'nobody' in namespace 'test'." \
    "empty listing explains what was searched"
export STUB_HOSTNAME="nobody-host"
run_helper list-all-backups
assert_contains "$ERR" "--all or --backup-id" \
    "empty default listing hints at the hostname filter"

echo "=== client failure is not an empty listing ==="
setup_case list-failure
export STUB_LIST_EXIT="255"
export STUB_LIST_STDERR="Error: authentication failed"
run_helper list-all-backups
assert_eq "255" "$RC" "list-all-backups propagates the client exit code"
assert_empty "$OUT" "failed listing prints nothing on stdout"
assert_contains "$ERR" "authentication failed" "client error is shown"
assert_contains "$ERR" "snapshot list' failed" "failure is explained"
run_helper list-all-backup-files
assert_eq "255" "$RC" "list-all-backup-files propagates the client exit code"
INPUT=""
run_helper restore-backup
assert_eq "255" "$RC" "restore-backup propagates the client exit code"
assert_not_contains "$OUT" "Select a backup" "failed restore shows no menu"

setup_case list-malformed
echo "this is not json" > "${CASE_DIR}/bad.json"
export STUB_SNAPSHOTS_FILE="${CASE_DIR}/bad.json"
run_helper list-all-backups
assert_eq "1" "$RC" "malformed client JSON exits 1"
assert_contains "$ERR" "unexpected output" "malformed client JSON is explained"
echo '[{"backup-type":"host","backup-id":"pbs-client","backup-time":1767225600}]' \
    > "${CASE_DIR}/bad2.json"
export STUB_SNAPSHOTS_FILE="${CASE_DIR}/bad2.json"
run_helper list-all-backups
assert_eq "1" "$RC" "snapshot without files exits 1"
assert_contains "$ERR" "unexpected output" "unexpected snapshot shape is explained"

echo "=== list-all-backup-files grouping ==="
setup_case list-files-all
run_helper list-all-backup-files
assert_eq "host/pbs-client/2026-01-01T00:00:00Z:
	backups-data.pxar.didx
	catalog.pcat1.didx
	index.json.blob
	rsa-encrypted.key.blob
vm/pbs-client/2026-01-01T00:00:00Z:
	drive.img.fidx
host/pbs-client/2026-01-03T00:00:00Z:
	(no files)" "$(cat "$OUT")" \
    "files are grouped by full snapshot identity, chronologically"
run_helper list-all-backup-files --all
assert_contains "$OUT" "	weird: name.pxar.didx" \
    "filename containing ': ' survives intact"

echo "=== list-backup-files ==="
setup_case list-one
run_helper list-backup-files host/pbs-client/2026-01-01T00:00:00Z
assert_eq "0" "$RC" "list-backup-files with a snapshot argument exits 0"
assert_contains "$OUT" "	backups-data.pxar.didx" "snapshot argument lists its files"
run_helper list-backup-files host/old-host/2026-01-02T00:00:00Z
assert_eq "0" "$RC" "snapshot argument finds other backup IDs"
run_helper list-backup-files host/pbs-client/2026-01-09T00:00:00Z
assert_eq "1" "$RC" "unknown snapshot argument exits 1"
assert_contains "$ERR" "no snapshot" "unknown snapshot is explained"
: > "$CLIENT_LOG"
run_helper list-backup-files --all host/pbs-client/2026-01-01T00:00:00Z
assert_eq "2" "$RC" "snapshot argument with --all is a usage error"
assert_empty "$CLIENT_LOG" "snapshot argument with --all does not contact PBS"
INPUT=$'2\n'
run_helper list-backup-files
assert_eq "0" "$RC" "menu selection exits 0"
assert_contains "$OUT" "vm/pbs-client/2026-01-01T00:00:00Z:" \
    "menu distinguishes same-timestamp snapshots by type"
assert_contains "$OUT" "	drive.img.fidx" "menu selection lists that snapshot's files"
INPUT=""
run_helper list-backup-files
assert_eq "1" "$RC" "menu EOF exits 1"
INPUT=$'99\n'
run_helper list-backup-files
assert_eq "1" "$RC" "out-of-range menu selection exits 1"
INPUT=$'banana\n'
run_helper list-backup-files
assert_eq "1" "$RC" "non-numeric menu selection exits 1"

setup_case list-octal
export STUB_SNAPSHOTS_FILE="$SNAPSHOTS_MANY"
INPUT=$'010\n'
run_helper list-backup-files
assert_contains "$OUT" "host/pbs-client/2026-01-01T09:00:00Z:" \
    "selection 010 means the tenth snapshot, not octal eight"
INPUT=$'08\n'
run_helper list-backup-files
assert_eq "0" "$RC" "selection 08 is accepted"
assert_contains "$OUT" "host/pbs-client/2026-01-01T07:00:00Z:" \
    "selection 08 means the eighth snapshot"

echo "=== restore-backup interactive safety ==="
setup_case restore-interactive
INPUT=$'1\n1\n1\n\n'
run_helper restore-backup
assert_eq "0" "$RC" "interactive restore with Enter confirmation exits 0"
assert_contains "$CLIENT_LOG" "ARG:restore" "interactive restore calls the client"
assert_contains "$CLIENT_LOG" "ARG:host/pbs-client/2026-01-01T00:00:00Z" \
    "interactive restore uses the selected snapshot"
assert_contains "$CLIENT_LOG" "ARG:backups-data.pxar.didx" \
    "interactive restore uses the selected archive"
assert_contains "$CLIENT_LOG" "ARG:${BACKUPS}/data1" \
    "interactive restore uses the selected directory"
assert_contains "$OUT" "Restore command:" "restore command is shown before confirming"

setup_case restore-eof-confirm
INPUT=$'1\n1\n1\n'
run_helper restore-backup
assert_eq "1" "$RC" "EOF at confirmation aborts"
assert_not_contains "$CLIENT_LOG" "ARG:restore" "EOF at confirmation does not restore"

setup_case restore-no-confirm
INPUT=$'1\n1\n1\nno\n'
run_helper restore-backup
assert_eq "1" "$RC" "'no' at confirmation aborts"
assert_not_contains "$CLIENT_LOG" "ARG:restore" "'no' at confirmation does not restore"
INPUT=$'1\n1\n1\ngarbage\n'
run_helper restore-backup
assert_eq "1" "$RC" "garbage at confirmation aborts"
assert_not_contains "$CLIENT_LOG" "ARG:restore" "garbage at confirmation does not restore"
INPUT=$'1\n1\n1\ny\n'
run_helper restore-backup
assert_eq "0" "$RC" "'y' at confirmation proceeds"
INPUT=$'1\n1\n1\nYES\n'
run_helper restore-backup
assert_eq "0" "$RC" "'YES' at confirmation proceeds"

setup_case restore-same-timestamp
INPUT=$'2\n1\n'"${CASE_DIR}/drive.img"$'\n\n'
run_helper restore-backup
assert_eq "0" "$RC" "same-timestamp vm restore exits 0"
assert_contains "$CLIENT_LOG" "ARG:vm/pbs-client/2026-01-01T00:00:00Z" \
    "same-timestamp snapshots restore the selected type"
assert_contains "$CLIENT_LOG" "ARG:drive.img.fidx" "vm archive is restored"
assert_contains "$CLIENT_LOG" "ARG:${CASE_DIR}/drive.img" \
    "file archive target is a file path"

setup_case restore-octal
export STUB_SNAPSHOTS_FILE="$SNAPSHOTS_MANY"
INPUT=$'09\n1\n'"${CASE_DIR}/restored"$'\n\n'
run_helper restore-backup
assert_eq "0" "$RC" "restore selection 09 exits 0"
assert_contains "$CLIENT_LOG" "ARG:host/pbs-client/2026-01-01T08:00:00Z" \
    "restore selection 09 means the ninth snapshot"

echo "=== restore-backup arguments and targets ==="
setup_case restore-noninteractive
target="${CASE_DIR}/new/nested/restored"
INPUT=""
run_helper restore-backup --yes \
    host/pbs-client/2026-01-01T00:00:00Z backups-data.pxar.didx "$target"
assert_eq "0" "$RC" "non-interactive restore exits 0"
assert_contains "$CLIENT_LOG" "ARG:$target" "non-interactive target is passed through"
if [ -d "$target" ]; then
    pass "missing target directory is created"
else
    fail "missing target directory is created"
fi

setup_case restore-positional-confirm
target="${CASE_DIR}/restored"
INPUT=""
run_helper restore-backup \
    host/pbs-client/2026-01-01T00:00:00Z backups-data.pxar.didx "$target"
assert_eq "1" "$RC" "positional restore without --yes still confirms (EOF aborts)"
assert_not_contains "$CLIENT_LOG" "ARG:restore" "unconfirmed positional restore does not run"
if [ -e "$target" ]; then
    fail "unconfirmed restore does not create the target"
else
    pass "unconfirmed restore does not create the target"
fi

setup_case restore-unknown-archive
run_helper restore-backup --yes \
    host/pbs-client/2026-01-01T00:00:00Z no-such.pxar.didx "${CASE_DIR}/restored"
assert_eq "1" "$RC" "unknown archive exits 1"
assert_contains "$ERR" "Available archive files:" "unknown archive lists what exists"
assert_not_contains "$CLIENT_LOG" "ARG:restore" "unknown archive does not restore"

setup_case restore-space-target
mkdir -p "${BACKUPS}/my data"
INPUT=$'1\n1\n2\n\n'
run_helper restore-backup
assert_eq "0" "$RC" "restore into a directory with a space exits 0"
assert_contains "$CLIENT_LOG" "ARG:${BACKUPS}/my data" \
    "directory with a space stays a single argument"

setup_case restore-custom-target
target="${CASE_DIR}/my restore dir"
INPUT=$'1\n1\n'"$target"$'\n\n'
run_helper restore-backup
assert_eq "0" "$RC" "custom absolute target exits 0"
assert_contains "$CLIENT_LOG" "ARG:$target" "custom target with spaces is one argument"

setup_case restore-dir-menu
mkdir -p "${BACKUPS}/real" "${BACKUPS}/.hidden"
ln -s "${BACKUPS}/real" "${BACKUPS}/linkdir"
INPUT=$'1\n1\n1\nno\n'
run_helper restore-backup
assert_contains "$OUT" "linkdir" "symlinked backup directory is offered"
assert_not_contains "$OUT" ".hidden" "hidden directory is not offered, matching backup"

setup_case restore-empty-backups
rmdir "${BACKUPS}/data1"
target="${CASE_DIR}/restored"
INPUT=$'1\n1\n'"$target"$'\n\n'
run_helper restore-backup
assert_eq "0" "$RC" "restore with no /backups directories exits 0"
assert_contains "$OUT" "no directories under" "empty /backups is explained"

setup_case restore-readonly-target
INPUT=""
run_helper restore-backup --yes \
    host/pbs-client/2026-01-01T00:00:00Z backups-data.pxar.didx /sys
assert_eq "1" "$RC" "read-only target directory exits 1"
assert_contains "$ERR" "not writable" "read-only target is explained"
assert_not_contains "$CLIENT_LOG" "ARG:restore" "read-only target does not restore"

setup_case restore-bad-targets
run_helper restore-backup --yes \
    host/pbs-client/2026-01-01T00:00:00Z backups-data.pxar.didx /
assert_eq "1" "$RC" "restoring over / is refused"
run_helper restore-backup --yes \
    host/pbs-client/2026-01-01T00:00:00Z backups-data.pxar.didx -
assert_eq "1" "$RC" "restoring to stdout is refused by the helper"
touch "${CASE_DIR}/a-file"
run_helper restore-backup --yes \
    host/pbs-client/2026-01-01T00:00:00Z backups-data.pxar.didx "${CASE_DIR}/a-file"
assert_eq "1" "$RC" "directory archive onto a file is refused"

echo "=== restore-backup file archives and options ==="
setup_case restore-blob-dir
run_helper restore-backup --yes \
    host/pbs-client/2026-01-01T00:00:00Z index.json.blob "${BACKUPS}/data1"
assert_eq "0" "$RC" "blob restore into a directory exits 0"
assert_contains "$CLIENT_LOG" "ARG:${BACKUPS}/data1/index.json" \
    "blob target directory gets the archive filename inside it"

setup_case restore-blob-existing
touch "${CASE_DIR}/index.json"
run_helper restore-backup --yes \
    host/pbs-client/2026-01-01T00:00:00Z index.json.blob "${CASE_DIR}/index.json"
assert_eq "1" "$RC" "existing blob target file is refused without --overwrite"
assert_not_contains "$CLIENT_LOG" "ARG:restore" "existing blob target does not restore"
run_helper restore-backup --yes --overwrite \
    host/pbs-client/2026-01-01T00:00:00Z index.json.blob "${CASE_DIR}/index.json"
assert_eq "0" "$RC" "--overwrite allows an existing blob target"
assert_contains "$CLIENT_LOG" "ARG:--overwrite" "--overwrite is passed to the client"
assert_contains "$CLIENT_LOG" "ARG:true" "--overwrite value is explicit"

setup_case restore-options
run_helper restore-backup --yes --allow-existing-dirs \
    --pattern 'etc/**/*.conf' --pattern '*.txt' \
    host/pbs-client/2026-01-01T00:00:00Z backups-data.pxar.didx "${CASE_DIR}/restored"
assert_eq "0" "$RC" "restore with options exits 0"
assert_contains "$CLIENT_LOG" "ARG:--allow-existing-dirs" \
    "--allow-existing-dirs is passed to the client"
assert_contains "$CLIENT_LOG" "ARG:--pattern=etc/**/*.conf" "first --pattern is passed unexpanded"
assert_contains "$CLIENT_LOG" "ARG:--pattern=*.txt" "second --pattern is passed unexpanded"
run_helper restore-backup --yes --pattern '*.txt' \
    host/pbs-client/2026-01-01T00:00:00Z index.json.blob "${CASE_DIR}/index.json"
assert_eq "2" "$RC" "--pattern with a file archive is a usage error"

setup_case restore-extra-opts
export PBS_RESTORE_CMD_APPEND_EXTRA_OPTS="--keyfile /tmp/test.key"
run_helper restore-backup --yes \
    host/pbs-client/2026-01-01T00:00:00Z backups-data.pxar.didx "${CASE_DIR}/restored"
assert_contains "$CLIENT_LOG" "ARG:--keyfile" "extra restore options are appended"
assert_contains "$CLIENT_LOG" "ARG:/tmp/test.key" "extra restore option values are appended"

setup_case restore-client-failure
export STUB_RESTORE_EXIT="7"
run_helper restore-backup --yes \
    host/pbs-client/2026-01-01T00:00:00Z backups-data.pxar.didx "${CASE_DIR}/restored"
assert_eq "7" "$RC" "restore propagates the client exit code"

setup_case restore-other-host
INPUT=$'1\n1\n1\n\n'
run_helper restore-backup --backup-id old-host
assert_eq "0" "$RC" "restore --backup-id exits 0"
assert_contains "$CLIENT_LOG" "ARG:host/old-host/2026-01-02T00:00:00Z" \
    "restore --backup-id restores that host's snapshot"

echo "=== send-mail-notification ==="
setup_case mail-unconfigured
run_helper send-mail-notification SUCCESS
assert_eq "0" "$RC" "mail helper exits 0 when SMTP is not configured"
assert_empty "$MAIL_LOG" "no mail is queued when SMTP is not configured"

setup_case mail-success
export SMTP_HOST="smtp.example.invalid"
export SMTP_FROM="backup@example.invalid"
export SMTP_TO="admin@example.invalid"
run_helper send-mail-notification SUCCESS
assert_eq "0" "$RC" "mail helper exits 0 on success"
assert_contains "$MAIL_LOG" "ARG:[PBS] Backup SUCCESS on pbs-client" \
    "mail subject names the status and host"
assert_contains "$MAIL_LOG" "Datastore: test-datastore" "mail body names the datastore"
assert_contains "$MAIL_LOG" "Namespace: test" "mail body names the namespace"
if [ -f "$PBS_CLIENT_NULLMAILER_TRIGGER" ]; then
    pass "nullmailer trigger is poked"
else
    fail "nullmailer trigger is poked"
fi

setup_case mail-invalid
export SMTP_HOST="smtp.example.invalid"
export SMTP_FROM="backup@example.invalid"
run_helper send-mail-notification FAILURE
assert_eq "1" "$RC" "missing SMTP_TO exits 1"
assert_contains "$ERR" "SMTP_FROM and SMTP_TO" "missing SMTP addresses are explained"
assert_empty "$MAIL_LOG" "missing SMTP_TO queues no mail"
run_helper send-mail-notification success
assert_eq "2" "$RC" "lowercase status is a usage error"
run_helper send-mail-notification SUCCESS extra
assert_eq "2" "$RC" "extra mail argument is a usage error"

setup_case mail-failure
export SMTP_HOST="smtp.example.invalid"
export SMTP_FROM="backup@example.invalid"
export SMTP_TO="admin@example.invalid"
export STUB_MAIL_EXIT="3"
run_helper send-mail-notification FAILURE
assert_eq "3" "$RC" "mail failure exit code propagates"

setup_case mail-trigger-failure
export SMTP_HOST="smtp.example.invalid"
export SMTP_FROM="backup@example.invalid"
export SMTP_TO="admin@example.invalid"
export PBS_CLIENT_NULLMAILER_TRIGGER="${CASE_DIR}/no-such-dir/trigger"
run_helper send-mail-notification SUCCESS
assert_eq "1" "$RC" "trigger failure exits 1, not success"
assert_contains "$ERR" "could not trigger" "trigger failure is explained"


echo "=== adversarial argument and target handling ==="
# An empty-string argument is an argument: it must not fall through
# into running the action.
setup_case empty-args
run_helper backupnow ""
assert_eq "2" "$RC" "backupnow with an empty argument exits 2"
if [ -e "$PBS_CLIENT_ATTEMPT_FILE" ]; then
    fail "backupnow with an empty argument does not start a backup"
else
    pass "backupnow with an empty argument does not start a backup"
fi
run_helper lastbackup ""
assert_eq "2" "$RC" "lastbackup with an empty argument exits 2"
run_helper pbs-helpers ""
assert_eq "2" "$RC" "pbs-helpers with an empty argument exits 2"
run_helper pbs-helpers logger_function
assert_eq "0" "$RC" "pbs-helpers can describe an internal library"
assert_contains "$OUT" "internal library" "library description is printed"
run_helper list-all-backups --ns one --ns two
assert_eq "2" "$RC" "repeated --ns is a usage error"
run_helper list-all-backups --backup-id one --backup-id two
assert_eq "2" "$RC" "repeated --backup-id is a usage error"
assert_empty "$CLIENT_LOG" "repeated options do not contact PBS"

# The root directory is refused however it is spelled.
setup_case restore-root
for root_target in "/" "//" "/." "${CASE_DIR}/../../.."; do
    : > "$CLIENT_LOG"
    run_helper restore-backup --yes host/pbs-client/2026-01-01T00:00:00Z \
        backups-data.pxar.didx "$root_target"
    assert_eq "1" "$RC" "restore target '$root_target' is refused"
    assert_not_contains "$CLIENT_LOG" "ARG:restore" \
        "restore target '$root_target' does not reach the client"
done
ln -s / "${CASE_DIR}/root-link"
run_helper restore-backup --yes host/pbs-client/2026-01-01T00:00:00Z \
    backups-data.pxar.didx "${CASE_DIR}/root-link"
assert_eq "1" "$RC" "restore target symlinked to / is refused"

# Dash-leading positionals cannot become client options.
setup_case restore-dash
run_helper restore-backup --yes host/pbs-client/2026-01-01T00:00:00Z \
    index.json.blob -- --repository=attacker@example.invalid:store
assert_eq "2" "$RC" "dash-leading restore target is a usage error"
assert_empty "$CLIENT_LOG" "dash-leading target does not contact PBS"
run_helper list-all-backups --ns=-evil
assert_eq "0" "$RC" "--ns=-evil is accepted as a namespace value"
assert_contains "$CLIENT_LOG" "ARG:--ns=-evil" \
    "dash-leading namespace is passed as one --ns=VALUE argument"

# Archive-name traversal and dangling symlinks.
setup_case restore-traversal
cat > "${CASE_DIR}/evil.json" <<'EOF'
[{"backup-type":"host","backup-id":"pbs-client","backup-time":1767225600,"size":10,
  "files":[{"filename":"../../evil.blob","size":1}]}]
EOF
export STUB_SNAPSHOTS_FILE="${CASE_DIR}/evil.json"
mkdir -p "${CASE_DIR}/dest"
run_helper restore-backup --yes host/pbs-client/2026-01-01T00:00:00Z \
    ../../evil.blob "${CASE_DIR}/dest"
assert_eq "1" "$RC" "archive name with a slash is refused for a directory target"
assert_not_contains "$CLIENT_LOG" "ARG:restore" "traversal archive does not reach the client"
export STUB_SNAPSHOTS_FILE="$SNAPSHOTS"
ln -s "${CASE_DIR}/nowhere" "${CASE_DIR}/dangling"
run_helper restore-backup --yes host/pbs-client/2026-01-01T00:00:00Z \
    index.json.blob "${CASE_DIR}/dangling"
assert_eq "1" "$RC" "dangling symlink file target is refused without --overwrite"
run_helper restore-backup --yes host/pbs-client/2026-01-01T00:00:00Z \
    backups-data.pxar.didx "${CASE_DIR}/dangling"
assert_eq "1" "$RC" "dangling symlink directory target is refused"
assert_contains "$ERR" "dangling symlink" "dangling symlink is explained"

# Existing directory targets imply --allow-existing-dirs, with a
# warning when the directory is not empty.
setup_case restore-existing-dir
mkdir -p "${CASE_DIR}/existing"
echo old > "${CASE_DIR}/existing/old.txt"
run_helper restore-backup --yes host/pbs-client/2026-01-01T00:00:00Z \
    backups-data.pxar.didx "${CASE_DIR}/existing"
assert_eq "0" "$RC" "restore into an existing directory succeeds"
assert_contains "$CLIENT_LOG" "ARG:--allow-existing-dirs" \
    "existing directory target implies --allow-existing-dirs"
assert_contains "$OUT" "not empty" "non-empty target warning is shown"
assert_contains "$OUT" "Repository:" "confirmation shows the repository"

# Extra restore options spanning a newline are all applied.
setup_case restore-extra-opts-newline
export PBS_RESTORE_CMD_APPEND_EXTRA_OPTS="--one
--two"
run_helper restore-backup --yes host/pbs-client/2026-01-01T00:00:00Z \
    backups-data.pxar.didx "${CASE_DIR}/new-target"
assert_eq "0" "$RC" "restore with multi-line extra options succeeds"
assert_contains "$CLIENT_LOG" "ARG:--one" "first extra option is applied"
assert_contains "$CLIENT_LOG" "ARG:--two" "extra option after a newline is applied"

# Malformed snapshot metadata is a clean error, not a jq cascade.
setup_case malformed-metadata
cat > "${CASE_DIR}/bad.json" <<'EOF'
[{"backup-type":"host","backup-id":"pbs-client","backup-time":1767225600,
  "verification":"ok","files":[]}]
EOF
export STUB_SNAPSHOTS_FILE="${CASE_DIR}/bad.json"
run_helper list-all-backups
assert_eq "1" "$RC" "string verification field is rejected"
assert_contains "$ERR" "unexpected output" "malformed metadata is explained"
cat > "${CASE_DIR}/bad.json" <<'EOF'
[{"backup-type":"host","backup-id":"pbs-client","backup-time":999999999999999,
  "files":[]}]
EOF
run_helper list-all-backups
assert_eq "1" "$RC" "absurd backup-time is rejected"

# Size rounding promotes to the next unit instead of printing 1024.00.
setup_case size-rounding
cat > "${CASE_DIR}/size.json" <<'EOF'
[{"backup-type":"host","backup-id":"pbs-client","backup-time":1767225600,
  "size":1048575,"files":[]}]
EOF
export STUB_SNAPSHOTS_FILE="${CASE_DIR}/size.json"
run_helper list-all-backups
assert_contains "$OUT" "1.00 MiB" "1048575 bytes rounds to 1.00 MiB, not 1024.00 KiB"

# A summary that cannot be printed aborts before the client runs.
setup_case restore-dev-full
printf '' | bash "${HELPERS_DIR}/restore-backup" --yes \
    host/pbs-client/2026-01-01T00:00:00Z backups-data.pxar.didx \
    "${CASE_DIR}/target" > /dev/full 2> "$ERR"
RC=$?
assert_eq "1" "$RC" "unprintable restore summary aborts"
assert_not_contains "$CLIENT_LOG" "ARG:restore" \
    "unprintable summary does not reach the client"

echo "=== helpers default to PBS_BACKUP_ID ==="
setup_case backup-id-default
export PBS_BACKUP_ID="old-host"
run_helper list-all-backups
assert_eq "0" "$RC" "list-all-backups exits 0"
assert_contains "$OUT" "host/old-host/" "snapshots for PBS_BACKUP_ID shown by default"
assert_not_contains "$OUT" "host/pbs-client/" "hostname snapshots not shown when PBS_BACKUP_ID set"

echo
if [ "$failures" -eq 0 ]; then
    echo "All helper tests passed"
    exit 0
else
    echo "${failures} helper test assertion(s) failed"
    exit 1
fi
