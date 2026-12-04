term.clear()
term.setCursorPos(1, 1)

local MARKER = "/.rebooted_for_update"
local justRebooted = fs.exists(MARKER)
if justRebooted then fs.delete(MARKER) end

if http and fs.exists("/update.lua") then
    print("Checking for updates...")
    local ok, changed = pcall(dofile, "/update.lua")
    if ok then
        for _, path in ipairs(changed) do
            if path == "startup.lua" and not justRebooted then
                local file = fs.open(MARKER, "w")
                file.close()
                print("Startup updated, rebooting...")
                sleep(1)
                os.reboot()
            end
        end
    else
        print("Update failed: " .. tostring(changed))
        sleep(2)
    end
end

shell.run("/menu")
