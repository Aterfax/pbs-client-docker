#!/usr/bin/env bash
# Fail if any tracked file contains a carriage return.
#
# CRLF in shell scripts, s6 run files, expect scripts or Dockerfiles
# breaks execution inside the Linux image. CI used to run dos2unix
# over the tree before building, which silently masked CRLF
# regressions instead of failing on them. Now the check fails, and
# .gitattributes (text=auto eol=lf) normalises endings on commit so
# the regression cannot be committed in the first place.
set -u

fail=0
while IFS= read -r file; do
    # Skip the submodule gitlink and anything not a regular file.
    [ -f "$file" ] || continue
    if grep -qU $'\r' "$file"; then
        echo "CRLF line endings: $file"
        fail=1
    fi
done < <(git ls-files)

if [ "$fail" -ne 0 ]; then
    echo
    echo "Convert the files above to LF line endings (e.g. dos2unix <file>,"
    echo "or let git normalise them: git add --renormalize .)."
    exit 1
fi

echo "All tracked files use LF line endings."
