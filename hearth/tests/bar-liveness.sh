#!/bin/sh
# Hang the bar controller and watch the renderer's stall handling and the
# respawned controller's first frame, with timestamps.
# Usage: ~/src/hearth/tests/nested-hyprland.sh tests/bar-liveness.sh HEARTH_BIN_DIR OUT_DIR [CONFIG_ROOT]
# CONFIG_ROOT overrides the root the controller loads (broken-config check).
set -eu
bin=$1 out=$2
root=$(cd "$(dirname "$0")/.." && pwd)
config=${3:-$root}
mkdir -p "$out"
output=$(hyprctl -j monitors | grep -o '"name": *"[^"]*"' | head -1 | sed 's/.*"\([^"]*\)"$/\1/')
dir=$(mktemp -d /tmp/bar-live-XXXXXX)
chmod 700 "$dir"
pids=
trap 'kill $pids 2>/dev/null || true; rm -rf -- "$dir"' EXIT
stamp() { while IFS= read -r line; do printf '%s %s\n' "$(date +%s.%N)" "$line"; done; }

"$bin/hearth-hub" --config "$root" >"$out/hub.log" 2>&1 &
pids="$pids $!"
for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/hearth/hub.sock" ] && break; sleep 0.2; done

"$bin/hearth" --layer --edge right --thickness 60 --exclusive --stall-timeout 2s \
  --monitor "$output" --channel bar --ui-socket "$dir/ui.sock" --config "$root" \
  --asset-root "$root/assets" --shader-root "$root/shaders" \
  2>&1 | stamp >"$out/renderer.log" &
pids="$pids $!"
for _ in $(seq 50); do [ -S "$dir/ui.sock" ] && break; sleep 0.1; done

# A stand-in for the supervisor: respawn after one second.
(
  hang=${BAR_HANG_AFTER_MS:-3000}
  # The trap ends this shell but not a hung controller, hence the timeout.
  while [ -d "$dir" ]; do
    BURL_BAR_TRACE=1 BAR_HANG_AFTER_MS=$hang \
    GUILE_LOAD_PATH="$HOME/src/hearth/scheme:$root/scheme${GUILE_LOAD_PATH:+:$GUILE_LOAD_PATH}" \
      timeout 60 guile --no-auto-compile "$root/tests/bar_hang.scm" --ui-socket "$dir/ui.sock" \
        --bin "$bin" --config "$config" -- "$output" 60 right 2>&1 | stamp
    printf '%s controller exited\n' "$(date +%s.%N)"
    hang=
    sleep 1
  done
) >"$out/controller.log" 2>&1 &
pids="$pids $!"
sleep "${BAR_SETTLE:-14}"
echo done
