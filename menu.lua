local config = dofile("/config.lua")
local slots = dofile("/slots.lua")
local nav = dofile("/nav.lua")
local idle = dofile("/idle.lua")
idle.setShell(shell)
local pos = dofile("/pos.lua")

local w, h = term.getSize()
local isColor = term.isColor()
local accentBg = isColor and colors.blue or colors.white
local accentFg = isColor and colors.white or colors.black

local function fuelText()
    local fuel = turtle.getFuelLevel()
    if fuel == "unlimited" then return "inf" end
    return tostring(fuel)
end

local function resetScreen()
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
end

local function pause()
    print()
    print("Press any key...")
    if config.get("remoteIdle") and not idle.active() then idle.open() end
    while true do
        local event, a, b, c = os.pullEvent()
        if event == "key" then return end
        if event == "rednet_message" then idle.handle(a, b, c) end
    end
end

local function writeAt(x, y, text, fg, bg)
    term.setCursorPos(x, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    term.write(text)
end

local function fillLine(y, bg)
    term.setCursorPos(1, y)
    term.setBackgroundColor(bg)
    term.clearLine()
end

local function refuelAll()
    shell.run("/strip", "fuel")
    pause()
end

local function checkUpdates()
    if not fs.exists("/update.lua") then
        print("update.lua not found.")
        return pause()
    end
    local ok, changed = pcall(loadfile("/update.lua"), true)
    if not ok then
        print("Update failed: " .. tostring(changed))
        return pause()
    end
    if #changed > 0 then
        print("Rebooting...")
        sleep(1)
        os.reboot()
    end
    pause()
end

local STATE_COLORS = { ok = colors.lime, unknown = colors.lightGray, low = colors.orange, missing = colors.orange }

local function showChecks(checks)
    resetScreen()
    fillLine(1, accentBg)
    writeAt(2, 1, "Item check", accentFg, accentBg)
    local y = 3
    for _, check in ipairs(checks) do
        local fg = colors.white
        if isColor then
            fg = STATE_COLORS[check.state] or colors.white
            if check.state == "missing" and check.required then fg = colors.red end
        end
        writeAt(2, y, ("%-18s%s"):format(check.label, check.state), fg, colors.black)
        y = y + 1
        if check.info then
            writeAt(4, y, check.info, colors.white, colors.black)
            y = y + 1
        end
    end
end

local function checkItems()
    slots.arrange()
    showChecks((slots.check()))
    writeAt(2, h, "Press any key", colors.white, colors.black)
    os.pullEvent("key")
end

local function hasSavedRun()
    local saved = nav.saved()
    return saved ~= nil and saved.job.phase ~= "done"
end

local function confirm(text)
    writeAt(2, h, text, colors.white, colors.black)
    while true do
        local _, key = os.pullEvent("key")
        if key == keys.enter or key == keys.numPadEnter then return true end
        if key == keys.backspace then return false end
    end
end

local function startMining()
    if hasSavedRun() then
        resetScreen()
        print("A saved run exists and will be")
        print("discarded if you start a new one.")
        if not confirm("Enter start new  Bksp cancel") then return end
        resetScreen()
    end
    slots.arrange()
    local checks, blocked, warnings = slots.check()
    if blocked or warnings then
        showChecks(checks)
        if blocked then
            writeAt(2, h - 1, "Cannot start.", colors.white, colors.black)
            writeAt(2, h, "Press any key", colors.white, colors.black)
            os.pullEvent("key")
            return
        end
        if not confirm("Enter start  Bksp cancel") then return end
        resetScreen()
    end
    shell.run("/strip")
    pause()
end

local function rename()
    local current = os.getComputerLabel()
    print("Current name: " .. (current or "none"))
    print("New name (empty keeps it):")
    local name = read()
    if name and name:match("%S") then
        os.setComputerLabel(name:match("^%s*(.-)%s*$"))
        print("Name set to " .. os.getComputerLabel())
        sleep(1)
    end
end

local function setPosition()
    print("Current: " .. pos.text())
    print("Stand next to the turtle, press F3.")
    write("X: ")
    local x = tonumber(read())
    write("Y: ")
    local y = tonumber(read())
    write("Z: ")
    local z = tonumber(read())
    write("Facing (n/e/s/w): ")
    local facing = pos.parseFacing(read())
    if not (x and y and z and facing) then
        print("Invalid input, nothing changed.")
    else
        pos.set({ x = math.floor(x), y = math.floor(y), z = math.floor(z), facing = facing })
        print("Position set to " .. pos.text())
    end
    sleep(1.5)
end

local function draw(title, items, selected, hint)
    resetScreen()
    fillLine(1, accentBg)
    local fuel = "Fuel " .. fuelText()
    local text = type(title) == "function" and title() or title
    writeAt(2, 1, text:sub(1, w - #fuel - 3), accentFg, accentBg)
    writeAt(w - #fuel, 1, fuel, accentFg, accentBg)

    local chestSlot = config.get("chestSlot")
    local modemSlot = config.get("modemSlot")
    local function mark(ok) return ok and "ok" or "--" end
    local chest = mark(slots.isChest(turtle.getItemDetail(chestSlot)))
    local modem = idle.active() and "on" or mark(slots.isModem(turtle.getItemDetail(modemSlot)))
    local scanner = mark(slots.isScanner(turtle.getItemDetail(config.get("scannerSlot"))))
    writeAt(2, 2, ("Chest %s  Modem %s  Scanner %s"):format(chest, modem, scanner), colors.white, colors.black)

    local rows = h - 4
    local offset = math.max(0, math.min(selected - rows, #items - rows))
    for i = offset + 1, math.min(#items, offset + rows) do
        local item = items[i]
        local y = 3 + i - offset
        if i == selected then
            fillLine(y, accentBg)
            writeAt(2, y, "> " .. item.label(), accentFg, accentBg)
        else
            writeAt(2, y, "  " .. item.label(), colors.white, colors.black)
        end
    end

    writeAt(2, h, hint, colors.white, colors.black)
    local version = "v" .. tostring(config.version)
    writeAt(w - #version, h, version, colors.white, colors.black)
end

local function visibleItems(all)
    local list = {}
    for _, item in ipairs(all) do
        if not item.visible or item.visible() then list[#list + 1] = item end
    end
    return list
end

local function runMenu(title, allItems, hint, canGoBack)
    local selected = 1
    while true do
        local items = visibleItems(allItems)
        if selected > #items then selected = #items end
        draw(title, items, selected, hint)
        local event, key, message, protocol = os.pullEvent()
        if event == "rednet_message" then
            idle.handle(key, message, protocol)
        elseif event == "turtle_inventory" then
            if not idle.active() then slots.arrange() end
        elseif event == "key" then
            local item = items[selected]
            if key == keys.up then
                selected = selected == 1 and #items or selected - 1
            elseif key == keys.down then
                selected = selected % #items + 1
            elseif (key == keys.left or key == keys.right) and item.change then
                item.change(key == keys.left and -1 or 1)
            elseif key == keys.backspace and canGoBack then
                return
            elseif key == keys.enter or key == keys.numPadEnter then
                if item.back then return end
                if item.run then
                    resetScreen()
                    local wasActive = idle.active()
                    if not item.keepRemote then idle.close() end
                    item.run()
                    if wasActive and not idle.active() then idle.open() end
                end
            end
        end
    end
end

local function numberItem(label, key, step, min)
    return {
        label = function() return ("%-15s< %d >"):format(label, config.get(key)) end,
        change = function(d) config.set(key, math.max(min, config.get(key) + d * step)) end,
    }
end

local function toggleItem(label, key)
    return {
        label = function() return ("%-15s< %s >"):format(label, config.get(key) and "on" or "off") end,
        change = function() config.set(key, not config.get(key)) end,
    }
end

local settingsItems = {
    {
        label = function()
            local value = config.get("branches")
            return ("%-15s< %s >"):format("Branches", value == 0 and "endless" or tostring(value))
        end,
        change = function(d) config.set("branches", math.max(0, config.get("branches") + d)) end,
    },
    numberItem("Branch length", "length", 1, 1),
    numberItem("Spacing", "spacing", 1, 2),
    numberItem("Min fuel", "minFuel", 50, 50),
    numberItem("Refuel to", "refuelTarget", 1000, 1000),
    numberItem("Check-in every", "commInterval", 1, 1),
    toggleItem("Drop trash", "dropTrash"),
    toggleItem("Vein mining", "veinMine"),
    toggleItem("Geo scanner", "geoScan"),
    numberItem("Max Y offset", "yRange", 1, 1),
    {
        label = function() return ("%-15s< %s >"):format("Scan pattern", config.get("pattern")) end,
        change = function() config.set("pattern", config.get("pattern") == "line" and "strip" or "line") end,
    },
    {
        label = function()
            local value = config.get("geoLength")
            return ("%-15s< %s >"):format("Line length", value == 0 and "endless" or tostring(value))
        end,
        change = function(d) config.set("geoLength", math.max(0, config.get("geoLength") + d * 16)) end,
    },
    toggleItem("Fuel from chest", "fuelFromChest"),
    {
        label = function()
            local value = config.get("targets")
            return ("%-15s %s"):format("Target ores", value == "" and "all" or value):sub(1, w - 4)
        end,
        keepRemote = true,
        run = function()
            local current = config.targetSet(config.get("targets")) or {}
            local selected = config.pickOres(current, config.loadSeenOres(), function(event, a, b, c)
                if event == "rednet_message" then idle.handle(a, b, c) end
            end)
            if selected then config.set("targets", config.targetText(selected)) end
        end,
    },
    {
        label = function()
            local group = config.get("group")
            return ("%-15s %s"):format("Group", (group and group ~= "") and group or "public")
        end,
        keepRemote = true,
        run = function()
            print("Remote group (like a password).")
            print("Remotes only see turtles of their group.")
            print("Current: " .. tostring(config.get("group") or ""))
            write("New group (empty = public): ")
            config.set("group", read() or "")
        end,
    },
    { label = function() return "Reset to defaults" end, run = config.reset },
}

local mainItems = {
    {
        label = function()
            local scanner = config.get("geoScan") and slots.isScanner(turtle.getItemDetail(config.get("scannerSlot")))
            if scanner and config.get("pattern") == "line" then
                local length = config.get("geoLength")
                return ("Start geo mining (%s)"):format(length == 0 and "endless" or tostring(length))
            end
            local count = config.get("branches")
            return ("Start strip mine (%sx%d)"):format(count == 0 and "inf" or tostring(count), config.get("length"))
        end,
        run = startMining,
    },
    {
        label = function() return "Resume saved run" end,
        visible = hasSavedRun,
        run = function()
            shell.run("/strip", "resume")
            pause()
        end,
    },
    { label = function() return "Check items" end, run = checkItems },
    {
        label = function() return "Settings" end,
        keepRemote = true,
        run = function() runMenu("Settings", settingsItems, "<> change  Bksp back", true) end,
    },
    { label = function() return "Refuel" end, run = refuelAll },
    {
        label = function() return "Unload into ender chest" end,
        run = function()
            shell.run("/strip", "unload")
            pause()
        end,
    },
    {
        label = function() return "Name: " .. (os.getComputerLabel() or "none") end,
        run = rename,
    },
    {
        label = function() return "Pos: " .. pos.text() end,
        run = setPosition,
    },
    {
        label = function() return "Diagnostics" end,
        run = function()
            shell.run("/diag")
            pause()
        end,
    },
    { label = function() return "Check for updates" end, run = checkUpdates },
    { label = function() return "Exit to shell" end, back = true },
}

slots.arrange()
if config.get("remoteIdle") then idle.open() end
runMenu(function() return os.getComputerLabel() or "Strip Miner" end, mainItems, "Arrows select  Enter ok", false)
idle.close()
resetScreen()
