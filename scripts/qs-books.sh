#!/usr/bin/env bash
set -euo pipefail
REPO=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/burl-books.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
for size in 1280x720 1600x1000; do
    QS_DISABLE_CRASH_HANDLER=1 "$REPO/scripts/qs-shot.sh" --size "$size" --settle 20000 \
        --log "$WORK/runtime.log" --decl "$REPO/tests/burl-books.qmlfrag" \
        --set 'screenState: host.cycleState' --set 'facePicker: null' \
        modules/dashboard/Content.qml "$WORK/books.png"
    cat "$WORK/runtime.log"
    if grep -qE 'BOOK-FAIL|TypeError|ReferenceError|SyntaxError|Cannot assign|Binding loop' "$WORK/runtime.log"; then
        exit 1
    fi
    grep -q BOOK-PASS "$WORK/runtime.log"
done
