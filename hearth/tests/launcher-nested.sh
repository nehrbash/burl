#!/bin/sh
# Open the launcher in a nested Hyprland, type a query in one burst and launch with Return.
# Usage: ~/src/hearth/tests/nested-hyprland.sh tests/launcher-nested.sh HEARTH_BIN_DIR OUT_DIR
set -eu
bin=$1 out=$2
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$out"
pid=
trap 'kill $pid 2>/dev/null || true' EXIT
# The hidden nested window never gets a frame to capture; a headless output does.
hyprctl output create headless BAR >/dev/null
hyprctl eval "hl.monitor({output='BAR',mode='1280x800@60',position='0x0',scale=1})" >/dev/null
hyprctl eval "hl.dispatch(hl.dsp.focus({monitor='BAR'}))" >/dev/null
sleep 1
fail() { echo "FAIL: $1"; tail -n 20 "$out/panel.log"; exit 1; }

"$bin/hearth" panel apps --config "$root" >"$out/panel.log" 2>&1 &
pid=$!
sleep 3
wtype alacritty
sleep 2
timeout 10 grim -o BAR "$out/typed.png" || echo "grim could not capture"
wtype -k BackSpace y -k Return
sleep 3
! kill -0 "$pid" 2>/dev/null || fail "Return did not close the launcher"
hyprctl clients | grep -qi 'class: *alacritty' || fail "Alacritty did not open"
# The release of Return can reach the renderer after the launcher has left.
! grep -E 'failed|rejected' "$out/panel.log" | grep -v 'Stale or disconnected renderer event' ||
  fail "the panel reported errors"
echo PASS
