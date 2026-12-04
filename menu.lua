local config = dofile("/config.lua")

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
    os.pullEvent("key")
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
    local before = fuelText()
    local chestSlot = config.get("chestSlot")
    for slot = 1, 16 do
        if slot ~= chestSlot then
            turtle.select(slot)
            turtle.refuel()
        end
    end
    turtle.select(1)
    print(("Fuel: %s -> %s"):format(before, fuelText()))
    pause()
end

local function checkUpdates()
    if not fs.exists("/update.lua") then
        print("update.lua not found.")
        return pause()
    end
    local ok, changed = pcall(dofile, "/update.lua")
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

local function draw(title, items, selected, hint)
    resetScreen()
    fillLine(1, accentBg)
    writeAt(2, 1, title, accentFg, accentBg)
    local fuel = "Fuel " .. fuelText()
    writeAt(w - #fuel, 1, fuel, accentFg, accentBg)

    local chestSlot = config.get("chestSlot")
    local modemSlot = config.get("modemSlot")
    local chestItem = turtle.getItemDetail(chestSlot)
    local modemItem = turtle.getItemDetail(modemSlot)
    local chest = chestItem and chestItem.name == config.chestItem and "ok" or ("slot " .. chestSlot)
    local modem = modemItem and modemItem.name:find("wireless_modem") and "ok" or ("slot " .. modemSlot)
    writeAt(2, 2, ("Chest: %s  Modem: %s"):format(chest, modem), colors.white, colors.black)

    for i, item in ipairs(items) do
        local y = 3 + i
        if i == selected then
            fillLine(y, accentBg)
            writeAt(2, y, "> " .. item.label(), accentFg, accentBg)
        else
            writeAt(2, y, "  " .. item.label(), colors.white, colors.black)
        end
    end

    writeAt(2, h, hint, colors.white, colors.black)
end

local function runMenu(title, items, hint, canGoBack)
    local selected = 1
    while true do
        draw(title, items, selected, hint)
        local event, key = os.pullEvent()
        if event == "key" then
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
                    item.run()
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

local settingsItems = {
    numberItem("Branches", "branches", 1, 1),
    numberItem("Branch length", "length", 1, 1),
    numberItem("Spacing", "spacing", 1, 2),
    numberItem("Min fuel", "minFuel", 50, 50),
    numberItem("Refuel to", "refuelTarget", 250, 250),
    numberItem("Check-in every", "commInterval", 1, 1),
    { label = function() return "Reset to defaults" end, run = config.reset },
    { label = function() return "Back" end, back = true },
}

local mainItems = {
    {
        label = function()
            return ("Start strip mine (%dx%d)"):format(config.get("branches"), config.get("length"))
        end,
        run = function()
            shell.run("/strip")
            pause()
        end,
    },
    {
        label = function() return "Settings" end,
        run = function() runMenu("Settings", settingsItems, "<> change  Bksp back", true) end,
    },
    { label = function() return "Refuel from inventory" end, run = refuelAll },
    {
        label = function() return "Unload into ender chest" end,
        run = function()
            shell.run("/strip", "unload")
            pause()
        end,
    },
    { label = function() return "Check for updates" end, run = checkUpdates },
    { label = function() return "Exit to shell" end, back = true },
}

runMenu("Strip Miner", mainItems, "Arrows select  Enter ok", false)
resetScreen()
