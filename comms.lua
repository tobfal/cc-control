local config = dofile("/config.lua")
local tools = dofile("/tools.lua")

local comms = {}

local PROTOCOL = config.protocolName()
local MODEM_SLOT = config.get("modemSlot")
local KNOWN = { config = true, ores = true, log = true, diag = true, status = true, pause = true, resume = true, home = true, unload = true, stop = true, update = true, refuel = true }

local side
local seen = {}

function comms.restoreTool()
    return tools.restore()
end

function comms.init()
    side = nil
    if tools.isModem(turtle.getItemDetail(MODEM_SLOT)) then
        side = tools.pickaxeSide()
    end
    return side ~= nil
end

function comms.enabled()
    return side ~= nil
end

local function swap()
    return tools.swap(side, MODEM_SLOT)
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
        local duplicate = false
        if id and forMe(message) and message.seq then
            local key = id .. ":" .. tostring(message.seq)
            duplicate = seen[key] == true
            seen[key] = true
        end
        if id and forMe(message) and duplicate then
            rednet.send(id, { type = "ack", id = os.getComputerID(), command = message.command, ok = KNOWN[message.command] == true }, PROTOCOL)
        elseif id and forMe(message) then
            local command = message.command
            rednet.send(id, { type = "ack", id = os.getComputerID(), command = command, ok = KNOWN[command] == true }, PROTOCOL)
            if command == "status" then
                rednet.send(id, getStatus(paused and "paused" or nil), PROTOCOL)
            elseif command == "config" then
                rednet.send(id, { type = "result", id = os.getComputerID(), command = "config", ok = true, message = "settings",
                    values = config.values() }, PROTOCOL)
            elseif command == "ores" then
                rednet.send(id, { type = "result", id = os.getComputerID(), command = "ores", ok = true, message = "ore list",
                    ores = config.loadSeenOres(), targets = config.get("targets") }, PROTOCOL)
            elseif command == "log" then
                local ok, code = dofile("/log.lua").upload()
                rednet.send(id, { type = "result", id = os.getComputerID(), command = "log", ok = ok,
                    message = ok and ("log uploaded, pastebin code " .. code) or code }, PROTOCOL)
            elseif command == "diag" then
                local ok, text = pcall(dofile("/log.lua").diag, getStatus(paused and "paused" or nil))
                rednet.send(id, { type = "result", id = os.getComputerID(), command = "diag", ok = ok and text ~= nil,
                    message = ok and (text and "diagnostics" or "config.lua outdated") or tostring(text), text = ok and text or nil }, PROTOCOL)
            elseif command == "pause" then
                paused = true
                rednet.broadcast(getStatus("paused"), PROTOCOL)
            elseif command == "resume" then
                paused = false
                deadline = os.clock()
            elseif command == "home" or command == "unload" or command == "stop" or command == "update" or command == "refuel" then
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
