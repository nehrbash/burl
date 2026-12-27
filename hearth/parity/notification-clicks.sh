#!/bin/sh
# A toast that has slid in takes the clicks on it; the window beneath gets only the others.
# Usage: HEARTH/tests/nested-hyprland.sh parity/notification-clicks.sh HEARTH TARGET_DIR
set -eu
hearth=$1 bin=$2
root=$(cd "$(dirname "$0")/.." && pwd)
dir=$(mktemp -d /tmp/burl-clicks-XXXXXX)
chmod 700 "$dir"
pids=
trap 'kill $pids 2>/dev/null || true; rm -rf -- "$dir"' EXIT
mkdir -m 700 "$dir/run" "$dir/state"
: >"$dir/mouse"
# The hidden nested window gets no frames, so nothing would slide in on it.
hyprctl output create headless CLICKS >/dev/null
hyprctl eval "hl.monitor({output='CLICKS',mode='1280x800@60',position='0x0',scale=1})" >/dev/null
hyprctl eval "hl.monitor({output='WAYLAND-1',disabled=true})" >/dev/null
sleep 1
dbus-daemon --session --nofork --print-address=3 3>"$dir/bus" 2>/dev/null &
pids="$pids $!"
alacritty -T under -e sh -c "stty raw -echo; printf '\\033[?1000h\\033[?1006h'; cat -v >'$dir/mouse'" \
  >/dev/null 2>&1 &
pids="$pids $!"
for _ in $(seq 50); do [ -s "$dir/bus" ] && break; sleep 0.1; done
DBUS_SESSION_BUS_ADDRESS=$(cat "$dir/bus")
export DBUS_SESSION_BUS_ADDRESS HEARTH_BIN="$bin"
"$bin/hearth-notifications" --socket "$dir/run/server.sock" --state "$dir/state/history.json" \
  --bus-address "$DBUS_SESSION_BUS_ADDRESS" --no-hyprland-fullscreen 2>"$dir/server.log" &
pids="$pids $!"
"$bin/hearth" --stage --monitor CLICKS --channel notification-popups --ui-socket "$dir/run/ui.sock" \
  --stage-control "$dir/run/control.sock" 2>"$dir/overlay.log" &
pids="$pids $!"
sleep 1
guile --no-auto-compile -L "$hearth/scheme" -L "$root/scheme" \
  "$root/scheme/burl/notification-popups.scm" \
  "$dir/run/ui.sock" "$dir/run/server.sock" "$dir/run/control.sock" 2>"$dir/popups.log" &
pids="$pids $!"
sleep 2

width=1280
click() { python3 -I "$hearth/tests/support/vptr.py" "$1" "$2"; sleep 0.3; }
presses() { grep -o '\[<0;[0-9]*;[0-9]*M' "$dir/mouse" | wc -l; }
logs() { cat "$dir/popups.log" "$dir/overlay.log" "$dir/server.log"; }

click 200 400
[ "$(presses)" -eq 1 ] || { echo "FAIL: the window does not report clicks"; exit 1; }
notify-send -a test "A toast" "with a body"
sleep 1.5
"$bin/hearth" stage status --socket "$dir/run/control.sock" | grep -q '"visible":true' ||
  { logs; echo "FAIL: no toast"; exit 1; }
# The expand button, the card's middle and its left edge.
for x in $((width - 41)) $((width - 200)) $((width - 400)); do click "$x" 41; done
got=$(($(presses) - 1))
[ "$got" -eq 0 ] || { echo "FAIL: $got of 3 clicks on the toast reached the window beneath"; exit 1; }
click 200 400
[ "$(presses)" -eq 2 ] || { echo "FAIL: clicks beside the toast do not reach the window"; exit 1; }
echo PASS
