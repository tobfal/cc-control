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

local function savedRun()
    if not fs.exists("/nav.lua") then return false end
    local ok, resumable = pcall(function()
        local nav = dofile("/nav.lua")
        local saved = nav.saved()
        if not saved or saved.job.phase == "done" or saved.job.halted then return false end
        return nav.load()
    end)
    return ok and resumable == true
end

if savedRun() then
    local seconds = 10
    local timer = os.startTimer(1)
    while true do
        term.clear()
        term.setCursorPos(1, 1)
        print("Unfinished run found.")
        print(("Resuming in %d s, press any key for the menu."):format(seconds))
        local event, id = os.pullEvent()
        if event == "key" then break end
        if event == "timer" and id == timer then
            seconds = seconds - 1
            if seconds <= 0 then
                shell.run("/strip", "resume")
                print()
                print("Press any key...")
                os.pullEvent("key")
                break
            end
            timer = os.startTimer(1)
        end
    end
end

shell.run("/menu")
