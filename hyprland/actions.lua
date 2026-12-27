local M = {}

local function exec(cmd) return hl.dsp.exec_cmd(cmd) end
local function quote(value) return "'" .. tostring(value):gsub("'", "'\"'\"'") .. "'" end

M.Media = {
  play_pause = function(player)
    return exec("playerctl play-pause" .. (player and " -p " .. quote(player) or ""))
  end,
  pause              = function() return exec("playerctl pause") end,
  next               = function() return exec("playerctl next") end,
  prev               = function() return exec("playerctl previous") end,
  mute_sink          = function() return exec("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle") end,
  mute_source        = function() return exec("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle") end,
  volume_up = function(step)
    return exec(string.format('wpctl set-volume -l "1.0" @DEFAULT_AUDIO_SINK@ %d%%+', step))
  end,
  volume_down = function(step)
    return exec(string.format('wpctl set-volume -l "1.0" @DEFAULT_AUDIO_SINK@ %d%%-', step))
  end,
  bright_up   = function() return exec("brightnessctl set 10%+") end,
  bright_down = function() return exec("brightnessctl set 10%-") end,
}

local root = "$HOME/.config/hearth/active"
local function panel(name) return exec("hearth-env hearth panel " .. quote(name)) end
local function record(arguments)
  return exec("HEARTH_RECORD_NOTIFY=burl hearth-env hearth-record toggle" .. arguments)
end
local function session(arguments)
  return exec("hearth-env " .. root .. "/libexec/session-worker ctl " .. arguments)
end

M.Shell = {
  panel      = panel,
  focus      = function() return session("toggle focusMode") end,
  dnd        = function() return session("toggle dnd") end,
  idle       = function() return session("toggle keepAwake") end,
  pip        = function() return session("pip") end,
  task       = function()
    return exec("hearth-env guile --no-auto-compile -L " .. root .. "/scheme "
                .. root .. "/scheme/burl/task-nudge.scm open")
  end,
  switcher   = function() return panel("switcher") end,
  cheatsheet = function() return panel("cheatsheet") end,
  launcher   = function() return panel("apps") end,
  session    = function() return panel("session") end,
  clipboard  = function() return panel("clipboard") end,
  emoji      = function() return panel("emoji") end,

  shot_full   = function() return exec("burl-screenshot") end,
  shot_region = function() return panel("areapicker") end,

  record        = function() return record("") end,
  record_sound  = function() return record(" --audio") end,
  record_region = function() return record(" --select") end,
}

local lock = "hearth-env " .. root .. "/libexec/lock"

-- The window switcher that lasts while Alt is held. Its panel reads this file: whether Alt
-- is still down, then how many windows on or back the presses so far have asked for.
local canopy = { held = false, steps = 0 }

local function canopy_write()
  local file = io.open((os.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/burl-canopy", "w")
  if not file then return end
  file:write(canopy.held and 1 or 0, " ", canopy.steps, "\n")
  file:close()
end

function M.Shell.canopy_step(step)
  return function()
    local open = canopy.held
    canopy.steps = open and canopy.steps + step or step
    canopy.held = true
    canopy_write()
    if not open then hl.dispatch(panel("canopy")) end
  end
end

function M.Shell.canopy_release()
  if not canopy.held then return end
  canopy.held = false
  canopy_write()
end

M.Sys = {
  lock      = function() return exec(lock) end,
  picker    = function() return exec("hyprpicker -a") end,
  shift_del = function() return exec("wtype -k delete") end,
}

-- Runs at once, from `hyprland.start': locks a session that began locked, as
-- greetd's warm login does, or that lost its lock with the compositor. One that
-- cannot be locked again ends rather than stay open.
function M.resume_lock()
  hl.exec_cmd('[ ! -e "$XDG_RUNTIME_DIR/burl-lock-on-start" ] || ' .. lock
              .. " --resume || hyprctl dispatch 'hl.dsp.exit()'")
end

return M
