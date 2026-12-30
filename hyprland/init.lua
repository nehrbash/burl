local M = {}
local directory = debug.getinfo(1, "S").source:sub(2):match("^(.*)/")

local function read_palette(path, colours)
  local file = io.open(path, "r")
  if not file then return end
  for line in file:lines() do
    local name, value = line:match("^%s*%$?([%w_]+)%s*=?%s+(%x+)%s*$")
    if name and #value == 6 then colours[name] = value end
  end
  file:close()
end

local function merge(target, overrides)
  for key, value in pairs(overrides or {}) do
    if type(value) == "table" and type(target[key]) == "table" then
      merge(target[key], value)
    else
      target[key] = value
    end
  end
  return target
end

function M.theme(path)
  local config = os.getenv("XDG_CONFIG_HOME") or os.getenv("HOME") .. "/.config"
  local colours = {}
  read_palette(directory .. "/default.txt", colours)
  read_palette(path or config .. "/hypr/scheme/current.conf", colours)
  local theme = {}

  function theme.rgb(name)
    return "rgb(" .. assert(colours[name], "Unknown palette role: " .. name) .. ")"
  end

  function theme.rgba(name, alpha)
    return "rgba(" .. assert(colours[name], "Unknown palette role: " .. name) .. (alpha or "ff") .. ")"
  end

  function theme.apply(overrides)
    local rgb, rgba = theme.rgb, theme.rgba
    local config = {
      general = { col = {
        active_border = rgba("primary", "e6"),
        inactive_border = rgba("outlineVariant", "aa"),
      } },
      decoration = { shadow = { color = rgba("surface", "d4") } },
      group = {
        col = {
          border_active = rgba("primary", "e6"),
          border_inactive = rgba("outlineVariant", "aa"),
          border_locked_active = rgba("primary", "e6"),
          border_locked_inactive = rgba("outlineVariant", "aa"),
        },
        groupbar = {
          text_color = rgb("onPrimary"),
          col = {
            active = rgba("primary", "d4"),
            inactive = rgba("outline", "d4"),
            locked_active = rgba("primary", "d4"),
            locked_inactive = rgba("secondary", "d4"),
          },
        },
      },
      misc = { background_color = rgb("surfaceContainer") },
    }
    local plugins = {}
    if hl.plugin and hl.plugin.hyprbars then
      plugins.hyprbars = {
        bar_color = rgb("surfaceContainer"),
        ["col.text"] = rgb("onSurface"),
        inactive_button_color = rgb("surfaceContainerLow"),
      }
    end
    if hl.plugin and hl.plugin.overview then
      plugins.overview = {
        panelColor = rgba("surface", "e6"),
        panelBorderColor = rgba("outlineVariant", "ff"),
        workspaceActiveBackground = rgba("primaryContainer", "99"),
        workspaceInactiveBackground = rgba("surfaceContainerHigh", "99"),
        workspaceActiveBorder = rgba("primary", "ff"),
        workspaceInactiveBorder = rgba("outlineVariant", "ff"),
      }
    end
    if next(plugins) then config.plugin = plugins end
    hl.config(merge(config, overrides))
  end

  return theme
end

-- Loads the plugins in the Home manifest, honouring the choices Burl's plugin
-- settings save. DEFAULTS maps a plugin id to its state while no choice is
-- saved; any other plugin loads.
function M.plugins(defaults)
  local config = os.getenv("XDG_CONFIG_HOME") or os.getenv("HOME") .. "/.config"
  local ok, paths = pcall(dofile, config .. "/hypr-plugins.lua")
  if not ok or type(paths) ~= "table" then return end
  local saved_ok, saved = pcall(dofile, config .. "/hypr/plugins-generated.lua")
  if not saved_ok or type(saved) ~= "table" then saved = {} end
  for _, path in ipairs(paths) do
    local id = type(path) == "string" and path:match("([^/]+)%.so$")
    if id then
      id = id:lower()
      local enabled = saved[id]
      if enabled == nil then enabled = (defaults or {})[id] ~= false end
      if enabled then hl.plugin.load(path) end
    end
  end
end

return M
