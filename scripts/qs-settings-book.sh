#!/usr/bin/env bash
set -euo pipefail
REPO=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/burl-settings.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
for size in 800x500 1100x800; do
    QS_DISABLE_CRASH_HANDLER=1 "$REPO/scripts/qs-shot.sh" --size "$size" --settle 25000 \
        --log "$WORK/runtime.log" --decl "$REPO/tests/burl-settings-book.qmlfrag" \
        --set 'nState.screen: Quickshell.screens[0]' --set 'nState.isWindow: true' \
        modules/nexus/Nexus.qml "$WORK/settings.png"
    cat "$WORK/runtime.log"
    if grep -qE 'SETTINGS-FAIL|TypeError|ReferenceError|SyntaxError|Cannot assign|Binding loop' "$WORK/runtime.log"; then
        exit 1
    fi
    grep -q SETTINGS-PASS "$WORK/runtime.log"
done
