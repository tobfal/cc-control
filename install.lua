local args = { ... }
local programs = { remote = true, dashboard = true, reactor = true, reactordisplay = true, mebridge = true, medisplay = true, gateway = true, display = true }
local program = programs[args[1]] and args[1] or "turtle"

if not http then error("HTTP API is disabled", 0) end

local response = http.get("https://raw.githubusercontent.com/tobfal/cc-control/main/config.lua?t=" .. os.epoch("utc"))
if not response then error("Download failed: config.lua", 0) end
local body = (response.readAll() or ""):gsub("\r\n", "\n")
response.close()
if not load(body, "=config.lua") then error("Broken file: config.lua", 0) end
local file = fs.open("/config.lua", "w")
file.write(body)
file.close()

local config = dofile("/config.lua")
local changed, info = config.update(program, true)
if not changed then error(tostring(info), 0) end
for _, path in ipairs(changed) do print("Installed " .. path) end

local OLD_DISPLAYS = { dashboard = "turtles", reactordisplay = "reactor", medisplay = "me" }
local VIEWS = { turtles = true, reactor = true, me = true }
local view = OLD_DISPLAYS[program] or (program == "display" and VIEWS[args[2]] and args[2])
if view then
    settings.set("display.view", view)
    settings.save()
end
if OLD_DISPLAYS[program] then program = "display" end

if program ~= "turtle" then
    file = fs.open("/startup.lua", "w")
    file.write('shell.run("/' .. program .. '")\n')
    file.close()
end

print(("%s v%s installed, rebooting..."):format(program, tostring(info)))
sleep(1)
os.reboot()
