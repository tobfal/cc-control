term.clear()
term.setCursorPos(1, 1)

if http and fs.exists("update.lua") then
    print("Checking for updates...")
    local ok, changed = pcall(dofile, "update.lua")
    if ok then
        for _, path in ipairs(changed) do
            if path == "startup.lua" then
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

shell.run("menu")
