local config = dofile("/config.lua")

local slots = {}

function slots.isChest(item)
    return item ~= nil and item.name == config.chestItem
end

function slots.isModem(item)
    return item ~= nil and item.name:find("wireless_modem") ~= nil
end

function slots.isScanner(item)
    return item ~= nil and item.name == config.scannerItem
end

local function matches(slot, test)
    return test(turtle.getItemDetail(slot))
end

local function findEmpty(exclude)
    for slot = 1, 16 do
        if not exclude[slot] and turtle.getItemCount(slot) == 0 then return slot end
    end
end

local function moveInto(target, test, reserved)
    if matches(target, test) then return true end

    local source
    for slot = 1, 16 do
        if slot ~= target and not reserved[slot] and matches(slot, test) then
            source = slot
            break
        end
    end
    if not source then return false end

    if turtle.getItemCount(target) > 0 then
        local exclude = { [target] = true, [source] = true }
        for slot in pairs(reserved) do exclude[slot] = true end
        local free = findEmpty(exclude)
        if not free then return false end
        turtle.select(target)
        turtle.transferTo(free)
    end

    turtle.select(source)
    turtle.transferTo(target)
    return matches(target, test)
end

local function equippedMatches(pattern)
    if turtle.getEquippedLeft and turtle.getEquippedRight then
        for _, item in ipairs({ turtle.getEquippedLeft() or false, turtle.getEquippedRight() or false }) do
            if item and item.name:find(pattern) then return true end
        end
        return false
    end
    for _, side in ipairs({ "left", "right" }) do
        local kind = peripheral.getType(side)
        if kind and kind:find(pattern) then return true end
    end
    return nil
end

local function fuelItemCount()
    local previous = turtle.getSelectedSlot()
    local count = 0
    for slot = 1, 16 do
        if turtle.getItemCount(slot) > 0 then
            turtle.select(slot)
            if turtle.refuel(0) then count = count + turtle.getItemCount(slot) end
        end
    end
    turtle.select(previous)
    return count
end

local function state(value)
    if value == nil then return "unknown" end
    return value and "ok" or "missing"
end

function slots.check()
    local checks = {}
    local function add(label, value, required, info)
        checks[#checks + 1] = { label = label, state = state(value), required = required, info = info }
    end

    add("Pickaxe", equippedMatches("pickaxe"), true)
    add("Chunk controller", equippedMatches("chunk"), false)
    add("Ender chest", slots.isChest(turtle.getItemDetail(config.get("chestSlot"))), false)
    add("Modem", slots.isModem(turtle.getItemDetail(config.get("modemSlot"))), false)
    add("Geo scanner", slots.isScanner(turtle.getItemDetail(config.get("scannerSlot"))), false)

    local fuel = turtle.getFuelLevel()
    if fuel == "unlimited" then
        add("Fuel", true, false, "unlimited")
    else
        local needed = math.max(config.get("branches"), 1) * (2 * config.get("spacing") + 4 * config.get("length"))
        local items = fuelItemCount()
        add("Fuel", fuel >= needed, false, ("%d/%d +%d items"):format(fuel, needed, items))
        if checks[#checks].state == "missing" then checks[#checks].state = "low" end
    end

    local blocked, warnings = false, false
    for _, check in ipairs(checks) do
        if check.state == "missing" or check.state == "low" then
            if check.required then blocked = true else warnings = true end
        end
    end
    return checks, blocked, warnings
end

function slots.arrange()
    local previous = turtle.getSelectedSlot()
    local chestSlot = config.get("chestSlot")
    local modemSlot = config.get("modemSlot")
    local chestOk = moveInto(chestSlot, slots.isChest, {})
    local modemOk = moveInto(modemSlot, slots.isModem, { [chestSlot] = chestOk })
    local scannerSlot = config.get("scannerSlot")
    local scannerOk = moveInto(scannerSlot, slots.isScanner, { [chestSlot] = chestOk, [modemSlot] = modemOk })
    turtle.select(previous)
    return chestOk, modemOk, scannerOk
end

return slots
