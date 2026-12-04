local config = dofile("/config.lua")

local comms = {}

local PROTOCOL = config.protocol
local MODEM_SLOT = config.get("modemSlot")
local KNOWN = { status = true, pause = true, resume = true, home = true, unload = true }

local side

local function isModem(item)
    return item ~= nil and item.name:find("wireless_modem") ~= nil
end

local function isPickaxe(item)
    return item ~= nil and item.name:find("pickaxe") ~= nil
end

local function detectPickaxeSide()
    if turtle.getEquippedLeft and turtle.getEquippedRight then
        if isPickaxe(turtle.getEquippedLeft()) then return "left" end
        if isPickaxe(turtle.getEquippedRight()) then return "right" end
    end
    return config.get("pickaxeSide")
end

local function sideHasModem(name)
    if turtle.getEquippedLeft and turtle.getEquippedRight then
        if name == "left" then return isModem(turtle.getEquippedLeft()) end
        return isModem(turtle.getEquippedRight())
    end
    return peripheral.hasType(name, "modem")
end

function comms.restoreTool()
    local pickaxeSlot
    for slot = 1, 16 do
        if isPickaxe(turtle.getItemDetail(slot)) then
            pickaxeSlot = slot
            break
        end
    end
    if not pickaxeSlot then return false end
    for _, name in ipairs({ "left", "right" }) do
        if sideHasModem(name) then
            local previous = turtle.getSelectedSlot()
            turtle.select(pickaxeSlot)
            local ok
            if name == "left" then
                ok = turtle.equipLeft()
            else
                ok = turtle.equipRight()
            end
            turtle.select(previous)
            return ok
        end
    end
    return false
end

function comms.init()
    side = nil
    if isModem(turtle.getItemDetail(MODEM_SLOT)) then
        side = detectPickaxeSide()
    end
    return side ~= nil
end

function comms.enabled()
    return side ~= nil
end

local function swap()
    local previous = turtle.getSelectedSlot()
    turtle.select(MODEM_SLOT)
    local ok
    if side == "left" then
        ok = turtle.equipLeft()
    else
        ok = turtle.equipRight()
    end
    turtle.select(previous)
    return ok
end

local function open()
    if not swap() then return false end
    if not peripheral.hasType(side, "modem") then
        swap()
        return false
    end
    rednet.open(side)
    return true
end

local function close()
    rednet.close(side)
    if not swap() then error("Could not re-equip the pickaxe.") end
end

local function forMe(message)
    if type(message) ~= "table" or message.type ~= "command" or type(message.command) ~= "string" then
        return false
    end
    local target = message.target
    return target == nil or target == os.getComputerID() or target == os.getComputerLabel()
end

function comms.checkIn(getStatus)
    if not side or not open() then return {} end

    local commands = {}
    local paused = false
    local deadline = os.clock() + config.get("listenTime")

    rednet.broadcast(getStatus(), PROTOCOL)

    while true do
        local timeout = paused and 10 or deadline - os.clock()
        if timeout <= 0 then break end
        local id, message = rednet.receive(PROTOCOL, timeout)
        if id and forMe(message) then
            local command = message.command
            rednet.send(id, { type = "ack", id = os.getComputerID(), command = command, ok = KNOWN[command] == true }, PROTOCOL)
            if command == "status" then
                rednet.send(id, getStatus(paused and "paused" or nil), PROTOCOL)
            elseif command == "pause" then
                paused = true
                rednet.broadcast(getStatus("paused"), PROTOCOL)
            elseif command == "resume" then
                paused = false
                deadline = os.clock()
            elseif command == "home" or command == "unload" then
                commands[#commands + 1] = command
                paused = false
            end
        elseif not id and paused then
            rednet.broadcast(getStatus("paused"), PROTOCOL)
        end
    end

    close()
    return commands
end

return comms
