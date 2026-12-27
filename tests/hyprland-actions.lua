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

local runtime = os.tmpname()
os.remove(runtime)
assert(os.execute("mkdir " .. runtime))
local getenv = os.getenv
os.getenv = function(name) return name == "XDG_RUNTIME_DIR" and runtime or getenv(name) end
local opened = 0
hl.dispatch = function(command)
  assert(command == "hearth-env hearth panel 'canopy'")
  opened = opened + 1
end
local function canopy()
  local file = assert(io.open(runtime .. "/burl-canopy"))
  local text = file:read("*a")
  file:close()
  return text
end
actions.Shell.canopy_step(1)()
actions.Shell.canopy_step(1)()
actions.Shell.canopy_step(-1)()
assert(opened == 1 and canopy() == "1 1\n", "presses with Alt held must not close the switcher")
actions.Shell.canopy_release()
assert(canopy() == "0 1\n", "letting go of Alt must reach the switcher")
actions.Shell.canopy_step(-1)()
assert(opened == 2 and canopy() == "1 -1\n")
os.getenv = getenv
os.execute("rm -r " .. runtime)
print("PASS: Hyprland actions quote their arguments, guard the lock and hold the switcher")
