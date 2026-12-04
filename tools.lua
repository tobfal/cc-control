local config = dofile("/config.lua")

local tools = {}

local SWAPPABLE_TYPES = { "modem", "geo_scanner", "geoScanner" }

function tools.isPickaxe(item)
    return item ~= nil and item.name:find("pickaxe") ~= nil
end

function tools.isModem(item)
    return item ~= nil and item.name:find("wireless_modem") ~= nil
end

function tools.isScanner(item)
    return item ~= nil and item.name == config.scannerItem
end

local function equipped(side)
    if side == "left" then return turtle.getEquippedLeft() end
    return turtle.getEquippedRight()
end

local function hasEquippedApi()
    return turtle.getEquippedLeft ~= nil and turtle.getEquippedRight ~= nil
end

local function holdsSwappable(side)
    if hasEquippedApi() then
        local item = equipped(side)
        return tools.isModem(item) or tools.isScanner(item)
    end
    for _, kind in ipairs(SWAPPABLE_TYPES) do
        if peripheral.hasType(side, kind) then return true end
    end
    return false
end

local function equip(side)
    if side == "left" then return turtle.equipLeft() end
    return turtle.equipRight()
end

function tools.pickaxeSide()
    if hasEquippedApi() then
        for _, side in ipairs({ "left", "right" }) do
            if tools.isPickaxe(equipped(side)) then return side end
        end
    end
    return config.get("pickaxeSide")
end

function tools.restore()
    local pickaxeSlot
    for slot = 1, 16 do
        if tools.isPickaxe(turtle.getItemDetail(slot)) then
            pickaxeSlot = slot
            break
        end
    end
    if not pickaxeSlot then return false end
    for _, side in ipairs({ "left", "right" }) do
        if holdsSwappable(side) then
            local previous = turtle.getSelectedSlot()
            turtle.select(pickaxeSlot)
            local ok = equip(side)
            turtle.select(previous)
            return ok
        end
    end
    return false
end

function tools.swap(side, slot)
    local previous = turtle.getSelectedSlot()
    turtle.select(slot)
    local ok = equip(side)
    turtle.select(previous)
    return ok
end

return tools
