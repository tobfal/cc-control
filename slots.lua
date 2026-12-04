local config = dofile("/config.lua")

local slots = {}

function slots.isChest(item)
    return item ~= nil and item.name == config.chestItem
end

function slots.isModem(item)
    return item ~= nil and item.name:find("wireless_modem") ~= nil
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

function slots.arrange()
    local previous = turtle.getSelectedSlot()
    local chestSlot = config.get("chestSlot")
    local modemSlot = config.get("modemSlot")
    local chestOk = moveInto(chestSlot, slots.isChest, {})
    local modemOk = moveInto(modemSlot, slots.isModem, { [chestSlot] = chestOk })
    turtle.select(previous)
    return chestOk, modemOk
end

return slots
