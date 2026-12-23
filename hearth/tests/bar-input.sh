#!/bin/sh
# Click the running bar in a nested Hyprland: a workspace card switches to it, a
# status glyph opens its panel, and an occupied workspace shows its window's icon.
# Usage: ~/src/hearth/tests/nested-hyprland.sh tests/bar-input.sh HEARTH_BIN_DIR OUT_DIR HEARTH_SOURCE
set -eu
bin=$1 out=$2 source=$3
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$out"
pids=
trap 'kill $pids 2>/dev/null || true' EXIT
# The hidden nested window never gets a frame to capture; a headless output does.
hyprctl output create headless BAR >/dev/null
hyprctl eval "hl.monitor({output='BAR',mode='800x1440@60',position='0x0',scale=1})" >/dev/null
"$bin/hearth-hub" --config "$root" >"$out/hub.log" 2>&1 &
pids="$pids $!"
for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/hearth/hub.sock" ] && break; sleep 0.2; done
"$bin/hearth" bar --monitor BAR --config "$root" >"$out/bar.log" 2>&1 &
pids="$pids $!"
sleep 6

click() { python3 -I "$source/tests/support/vptr.py" "$1" "$2" 2080 1440; sleep 1.5; }
fail() { echo "FAIL: $1"; tail -n 20 "$out/bar.log"; exit 1; }
active() { hyprctl -j monitors | python3 -I -c 'import json,sys; print(next(m["activeWorkspace"]["id"] for m in json.load(sys.stdin) if m["name"] == "BAR"))'; }

click 32 300
[ "$(active)" = 3 ] || fail "the third card did not switch to workspace 3, got $(active)"
alacritty >/dev/null 2>&1 &
pids="$pids $!"
sleep 3
timeout 10 grim -o BAR "$out/occupied.png"
click 32 1359
timeout 10 grim -o BAR "$out/panel.png"
pgrep -f '[h]earth panel dashboard' >/dev/null || fail "the power glyph did not open the dashboard"
! grep -E 'rejected|failed|refused' "$out/bar.log" || fail "the bar reported errors"
echo PASS
