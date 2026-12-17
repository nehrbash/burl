#!/bin/sh
# Run hearth-hub and the woodland bar in a nested Hyprland and capture the bar.
# Usage: ~/src/hearth/tests/nested-hyprland.sh tests/bar-nested.sh HEARTH_BIN_DIR OUT_DIR [SCRIPT]
# SCRIPT, when given, replaces the bar controller (liveness fault injection).
set -eu
bin=$1 out=$2 script=${3:-}
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$out"
output=$(hyprctl -j monitors | grep -o '"name": *"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
pids=
trap 'kill $pids 2>/dev/null || true' EXIT
"$bin/hearth-hub" --config "$root" >"$out/hub.log" 2>&1 &
pids="$pids $!"
for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/hearth/hub.sock" ] && break; sleep 0.2; done
if [ -n "$script" ]; then
  "$bin/hearth" run "$script" --surface layer --channel bar --monitor "$output" --edge right \
    --thickness 60 --exclusive --config "$root" -- "$output" >"$out/bar.log" 2>&1 &
else
  "$bin/hearth" bar --monitor "$output" --config "$root" >"$out/bar.log" 2>&1 &
fi
pids="$pids $!"
sleep "${BAR_SETTLE:-6}"
grim -o "$output" "$out/screen.png"
echo "captured $out/screen.png"
${BAR_AFTER:-true}
