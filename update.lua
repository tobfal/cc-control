local force = ...

if not http then error("HTTP API is disabled", 0) end
if not fs.exists("/config.lua") then error("config.lua not found", 0) end

local config = dofile("/config.lua")
if type(config.update) ~= "function" then error("config.lua is outdated, run the installer again", 0) end
local oldVersion = tostring(config.version or "unknown")
local changed, info = config.update("turtle", force == true)
if not changed then error(tostring(info), 0) end

for _, path in ipairs(changed) do print("Updated " .. path) end
if #changed == 0 then
    print(("Version v%s is up to date."):format(oldVersion))
elseif info ~= oldVersion then
    print(("Updated from v%s to v%s."):format(oldVersion, info))
else
    print(("Version v%s, files refreshed."):format(info))
end

return changed
