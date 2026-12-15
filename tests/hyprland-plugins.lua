local burl = dofile("hyprland/init.lua")
local loaded
hl = { plugin = { load = function(path) loaded[#loaded + 1] = path end } }

local root = os.tmpname()
os.remove(root)
assert(os.execute("mkdir -p '" .. root .. "/hypr'"))
local getenv = os.getenv
os.getenv = function(name)
  if name == "XDG_CONFIG_HOME" then return root end
  return getenv(name)
end

local function save(path, text)
  local file = assert(io.open(root .. "/" .. path, "w"))
  file:write(text)
  file:close()
end

local function load(defaults)
  loaded = {}
  burl.plugins(defaults)
  return table.concat(loaded, " ")
end

assert(load() == "", "a missing manifest loads nothing")

save("hypr-plugins.lua", 'return { "/p/hyprbars.so", "/p/Hyprspace.so", "/p/frames.so", "/p/readme.txt" }\n')
assert(load() == "/p/hyprbars.so /p/Hyprspace.so /p/frames.so", "without choices every plugin loads")
assert(load({ hyprbars = false }) == "/p/Hyprspace.so /p/frames.so", "defaults apply while no choice is saved")

save("hypr/plugins-generated.lua", 'return {\n  ["hyprbars"] = true,\n  ["hyprspace"] = false,\n}\n')
assert(load({ hyprbars = false }) == "/p/hyprbars.so /p/frames.so", "saved choices override defaults, ids are lower case")

save("hypr/plugins-generated.lua", "return {")
assert(load({ hyprbars = false }) == "/p/Hyprspace.so /p/frames.so", "an unreadable settings file falls back to defaults")

os.getenv = getenv
os.execute("rm -rf '" .. root .. "'")
print("PASS: Hyprland plugin manifest, saved choices and defaults")
