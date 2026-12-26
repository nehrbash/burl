local ran
hl = {
  dsp = { exec_cmd = function(command) return command end },
  exec_cmd = function(command) ran = command end,
}
local actions = dofile("hyprland/actions.lua")
assert(actions.Media.play_pause() == "playerctl play-pause")
assert(actions.Media.play_pause("player one") == "playerctl play-pause -p 'player one'")
assert(actions.Shell.clipboard() == "hearth-env hearth panel 'clipboard'")
assert(actions.Shell.panel("a'b") == "hearth-env hearth panel 'a'\"'\"'b'")
assert(actions.Sys.lock() == "hearth-env $HOME/.config/hearth/active/libexec/lock")
assert(actions.Shell.record_sound()
       == "HEARTH_RECORD_NOTIFY=burl hearth-env hearth-record toggle --audio")
assert(not ran)
actions.resume_lock()
assert(ran:find("libexec/lock --resume || hyprctl dispatch", 1, true),
       "a session that cannot be locked again must end")
print("PASS: Hyprland actions quote their arguments and guard the lock")
