#!/bin/sh
# Rest the pointer on the running bar in a nested Hyprland: popouts follow it, a
# click keeps one open, and the wheel steps workspaces.
# Usage: ~/src/hearth/tests/nested-hyprland.sh tests/bar-hover.sh HEARTH_BIN_DIR OUT_DIR HEARTH_SOURCE [SCALE]
# The wheel is only turned over the workspaces: elsewhere it changes the real
# volume and brightness.
set -eu
bin=$1 out=$2 source=$3 scale=${4:-1}
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$out"
pids=
trap 'kill $pids 2>/dev/null || true' EXIT
mode=$(python3 -I -c "print('%dx%d' % (800 * $scale, 1440 * $scale))")
hyprctl output create headless BAR >/dev/null
hyprctl eval "hl.monitor({output='BAR',mode='$mode@60',position='0x0',scale=$scale})" >/dev/null
"$bin/hearth-hub" --config "$root" >"$out/hub.log" 2>&1 &
pids="$pids $!"
for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/hearth/hub.sock" ] && break; sleep 0.2; done
"$bin/hearth" bar --monitor BAR --config "$root" >"$out/bar.log" 2>&1 &
pids="$pids $!"
sleep 6

control="$XDG_RUNTIME_DIR/hearth/panel/control.sock"
pointer() { python3 -I "$source/tests/support/vptr.py" "$1" "$2" 2080 1440 "$3"; }
# The open popout's own account: focus, pointer, frames and any input it refused.
status() {
  python3 -I -c 'import socket,sys
s = socket.socket(socket.AF_UNIX); s.settimeout(3); s.connect(sys.argv[1])
s.sendall(b"{\"command\":\"status\"}\n"); print("popout:", s.makefile().readline().strip())' "$control" 2>&1 | tail -n 1
}
fail() { echo "FAIL: $1"; status; hyprctl cursorpos; tail -n 20 "$out/bar.log"; exit 1; }
active() { hyprctl -j monitors | python3 -I -c 'import json,sys; print(next(m["activeWorkspace"]["id"] for m in json.load(sys.stdin) if m["name"] == "BAR"))'; }
# The panel of this session: its control socket is an argument of the renderer.
shown() { pgrep -af "[-]-stage-control $control" >/dev/null; }
panel() { ps -eo args | grep -F "$XDG_RUNTIME_DIR/hearth/panel/ui.sock $1 " | grep -v grep >/dev/null; }
await() { for _ in $(seq 40); do if "$@"; then return 0; fi; sleep 0.1; done; return 1; }
gone() { ! shown; }

pointer 32 1359 move
await panel power || fail "resting on the power glyph did not open its popout"
sleep 1.5
timeout 10 grim -o BAR "$out/power.png"
pointer 32 1329 move
await panel power && await panel bluetooth || true
sleep 2
shown || fail "no popout for the next glyph"
panel power && fail "the popout did not follow the pointer"
pointer 700 200 move
await gone || fail "leaving did not close the popout"
pointer 32 1359 move
await panel power || fail "the popout did not come back"
sleep 1
pointer 32 1359 click
pointer 700 200 move
sleep 1.5
shown || fail "a clicked popout did not stay"
pointer 32 1359 click
await gone || fail "a second click did not close it"

pointer 32 300 click
sleep 1
[ "$(active)" = 3 ] || fail "workspace 3 is not active, got $(active)"
pointer 32 300 down
sleep 1
[ "$(active)" = 4 ] || fail "the wheel did not step to workspace 4, got $(active)"
alacritty >/dev/null 2>&1 &
pids="$pids $!"
alacritty >/dev/null 2>&1 &
pids="$pids $!"
sleep 3
pointer 700 200 move
pointer 32 380 move
await panel workspace || fail "resting on a workspace with two windows did not list them"
sleep 2
timeout 10 grim -o BAR "$out/workspace.png"
focused() { hyprctl -j activewindow | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("address"))'; }
before=$(focused)
pointer 236 333 move
# Long enough for the bar to be asking the popout about the pointer as it closes.
sleep 0.3
pointer 236 333 click
await gone || fail "choosing a window did not close the list"
sleep 0.5
[ "$(focused)" != "$before" ] || fail "choosing a window did not focus it"
! grep -E '^bar: .*(rejected|failed|refused|cannot|lost)' "$out/bar.log" || fail "the bar reported errors"
echo PASS
