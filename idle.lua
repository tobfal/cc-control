local config = dofile("/config.lua")
local tools = dofile("/tools.lua")
local slots = dofile("/slots.lua")
local nav = dofile("/nav.lua")
local log = dofile("/log.lua")
local pos = dofile("/pos.lua")

local idle = {}

local function proto()
    return config.protocolName()
end
local side
local active = false
local programShell

function idle.setShell(value)
    programShell = value
end

local SETTABLE = {
    pattern = "string", geoLength = "number", branches = "number", length = "number",
    spacing = "number", minFuel = "number", refuelTarget = "number", commInterval = "number",
    dropTrash = "boolean", veinMine = "boolean", geoScan = "boolean", fuelFromChest = "boolean",
    group = "string", yRange = "number", targets = "string",
}

function idle.active()
    return active
end

function idle.open()
    if active or not rednet then return false end
    tools.restore()
    slots.arrange()
    local modemSlot = config.get("modemSlot")
    if not slots.isModem(turtle.getItemDetail(modemSlot)) then return false end
    local pickaxeSide = tools.pickaxeSide()
    if not tools.swap(pickaxeSide, modemSlot) then return false end
    if not peripheral.hasType(pickaxeSide, "modem") then
        tools.swap(pickaxeSide, modemSlot)
        return false
    end
    rednet.open(pickaxeSide)
    side = pickaxeSide
    active = true
    return true
end

function idle.close()
    if not active then return end
    rednet.close(side)
    tools.swap(side, config.get("modemSlot"))
    tools.restore()
    active = false
end

local function forMe(message)
    if type(message) ~= "table" or message.type ~= "command" or type(message.command) ~= "string" then
        return false
    end
    local target = message.target
    return target == nil or target == os.getComputerID() or target == os.getComputerLabel()
end

local function savedRun()
    local saved = nav.saved()
    if saved and saved.job.phase ~= "done" then return saved end
    return nil
end

local function status()
    local saved = savedRun()
    return {
        type = "status",
        id = os.getComputerID(),
        label = os.getComputerLabel(),
        phase = "idle",
        saved = saved and saved.job.phase or nil,
        fuel = turtle.getFuelLevel(),
        fuelLimit = turtle.getFuelLimit(),
        version = config.version,
        world = pos.get(),
        pattern = config.get("pattern"),
        lineLength = config.get("geoLength"),
        branches = config.get("branches"),
        length = config.get("length"),
        chest = slots.isChest(turtle.getItemDetail(config.get("chestSlot"))),
        modem = true,
        scanner = slots.isScanner(turtle.getItemDetail(config.get("scannerSlot"))),
        targets = config.get("targets"),
    }
end

local function reply(id, command, ok, message, extra)
    local data = { type = "result", id = os.getComputerID(), command = command, ok = ok, message = message }
    for k, v in pairs(extra or {}) do data[k] = v end
    rednet.send(id, data, proto())
end

local MOVES = {
    up = { move = turtle.up, dig = turtle.digUp, detect = turtle.detectUp, attack = turtle.attackUp },
    down = { move = turtle.down, dig = turtle.digDown, detect = turtle.detectDown, attack = turtle.attackDown },
    forward = { move = turtle.forward, dig = turtle.dig, detect = turtle.detect, attack = turtle.attack },
}

local function digMove(dir)
    local m = MOVES[dir]
    for _ = 1, 20 do
        if m.move() then
            pos.step(dir)
            return true
        end
        if turtle.getFuelLevel() == 0 then return false end
        if m.detect() then
            if not m.dig() then return false end
        else
            m.attack()
            sleep(0.2)
        end
    end
    return false
end

local function moveBy(dir, count)
    local done = 0
    for _ = 1, count do
        local ok
        if dir == "left" or dir == "right" then
            if dir == "left" then
                ok = turtle.turnLeft()
            else
                ok = turtle.turnRight()
            end
            if ok then pos.step(dir) end
        elseif dir == "back" then
            ok = turtle.back()
            if ok then
                pos.step("back")
            else
                for _ = 1, 2 do
                    turtle.turnLeft()
                    pos.step("left")
                end
                ok = digMove("forward")
                for _ = 1, 2 do
                    turtle.turnLeft()
                    pos.step("left")
                end
            end
        else
            ok = digMove(dir)
        end
        if not ok then break end
        done = done + 1
    end
    return done
end

local function withPickaxe(fn)
    idle.close()
    local ok, err = pcall(fn)
    idle.open()
    if not ok then log.write("idle action failed: %s", tostring(err)) end
    return ok, err
end

local function runStrip(...)
    local args = { ... }
    if not programShell then
        log.write("idle: no shell available to run strip")
        return false
    end
    return withPickaxe(function() programShell.run("/strip", table.unpack(args)) end)
end

local handlers = {}

function handlers.status(id)
    rednet.send(id, status(), proto())
end

function handlers.set(id, message)
    local kind = SETTABLE[message.key]
    if not kind or type(message.value) ~= kind then
        return reply(id, "set", false, "unknown setting or wrong type")
    end
    if message.key == "pattern" and message.value ~= "line" and message.value ~= "strip" then
        return reply(id, "set", false, "pattern must be line or strip")
    end
    if message.key == "targets" then
        config.set("targets", config.targetText(config.targetSet(message.value)))
        local value = config.get("targets")
        return reply(id, "set", true, "target ores: " .. (value == "" and "all" or value))
    end
    if message.key == "group" then
        reply(id, "set", true, "group set to '" .. message.value .. "', the turtle now only answers that group")
        config.set("group", message.value)
        return
    end
    config.set(message.key, message.value)
    reply(id, "set", true, message.key .. " = " .. tostring(message.value))
end

function handlers.name(id, message)
    if type(message.value) ~= "string" or not message.value:match("%S") then
        return reply(id, "name", false, "empty name")
    end
    os.setComputerLabel(message.value)
    reply(id, "name", true, "name set to " .. message.value)
end

function handlers.setpos(id, message)
    local facing = pos.parseFacing(message.facing)
    local x, y, z = tonumber(message.x), tonumber(message.y), tonumber(message.z)
    if not (x and y and z and facing) then return reply(id, "setpos", false, "x, y, z and facing expected") end
    if savedRun() then return reply(id, "setpos", false, "a saved run exists, finish or discard it first") end
    pos.set({ x = math.floor(x), y = math.floor(y), z = math.floor(z), facing = facing })
    reply(id, "setpos", true, "position " .. pos.text())
end

function handlers.move(id, message)
    local dir, count = message.dir, tonumber(message.count) or 1
    if not (MOVES[dir] or dir == "back" or dir == "left" or dir == "right") then
        return reply(id, "move", false, "unknown direction")
    end
    if savedRun() then return reply(id, "move", false, "a saved run exists, resume, home or discard it first") end
    local done = 0
    withPickaxe(function() done = moveBy(dir, math.max(1, math.min(count, 256))) end)
    reply(id, "move", done == count, ("moved %s %d of %d"):format(dir, done, count))
end

function handlers.gotoy(id, message)
    local here = pos.get()
    local current, target = here and here.y, tonumber(message.value)
    if not current then return reply(id, "gotoy", false, "position unknown, set it first") end
    if not target then return reply(id, "gotoy", false, "number expected") end
    if savedRun() then return reply(id, "gotoy", false, "a saved run exists, resume, home or discard it first") end
    local dir = target > current and "up" or "down"
    local count = math.abs(target - current)
    local done = 0
    withPickaxe(function() done = moveBy(dir, count) end)
    reply(id, "gotoy", done == count, "now at " .. pos.text())
end

function handlers.start(id, message)
    if savedRun() and not message.force then
        return reply(id, "start", false, "a saved run exists, resume, home or start with force")
    end
    local aside = tonumber(message.aside)
    if aside and aside ~= 0 then
        local count = math.min(math.abs(math.floor(aside)), 256)
        local turn, back = aside > 0 and "right" or "left", aside > 0 and "left" or "right"
        local done = 0
        withPickaxe(function()
            moveBy(turn, 1)
            done = moveBy("forward", count)
            moveBy(back, 1)
        end)
        log.write("start: moved %d of %d blocks to the %s", done, count, turn)
        if done < count then
            return reply(id, "start", false, ("moved %d of %d blocks to the %s, not started"):format(done, count, turn))
        end
        reply(id, "start", true, ("moved %d blocks to the %s, starting"):format(count, turn))
    else
        reply(id, "start", true, "starting")
    end
    runStrip()
end

function handlers.resume(id)
    if not savedRun() then return reply(id, "resume", false, "no saved run") end
    reply(id, "resume", true, "resuming")
    runStrip("resume")
end

function handlers.home(id)
    if not savedRun() then return reply(id, "home", false, "no saved run, already home") end
    if not nav.load() then return reply(id, "home", false, "saved run could not be loaded") end
    local job = nav.job()
    job.phase = "returning"
    job.halted = nil
    nav.save()
    reply(id, "home", true, "returning to start")
    runStrip("resume")
end

function handlers.discard(id)
    local saved = nav.saved()
    if saved and saved.job.startPos then
        pos.set(pos.fromNav(saved.job.startPos, saved.x, saved.y, saved.z, saved.facing))
    end
    nav.clear()
    reply(id, "discard", true, "saved run discarded")
end

function handlers.unload(id)
    reply(id, "unload", true, "unloading")
    runStrip("unload")
end

function handlers.refuel(id)
    local before = turtle.getFuelLevel()
    runStrip("fuel")
    reply(id, "refuel", true, ("fuel %s -> %s"):format(tostring(before), tostring(turtle.getFuelLevel())))
end

function handlers.update(id)
    local ok, changed = pcall(loadfile("/update.lua"), true)
    if not ok then return reply(id, "update", false, tostring(changed)) end
    local fresh = dofile("/config.lua")
    if #changed == 0 then return reply(id, "update", true, "v" .. tostring(fresh.version) .. " is up to date") end
    reply(id, "update", true, "updated to v" .. tostring(fresh.version) .. ", rebooting")
    sleep(1)
    os.reboot()
end

function handlers.config(id)
    reply(id, "config", true, "settings", { values = config.values() })
end

function handlers.ores(id)
    reply(id, "ores", true, "ore list", { ores = config.loadSeenOres(), targets = config.get("targets") })
end

function handlers.log(id)
    local ok, code = dofile("/log.lua").upload()
    reply(id, "log", ok, ok and ("log uploaded, pastebin code " .. code) or code)
end

function handlers.diag(id)
    local ok, text = pcall(dofile("/log.lua").diag, status())
    if not ok then return reply(id, "diag", false, tostring(text)) end
    if not text then return reply(id, "diag", false, "config.lua outdated") end
    reply(id, "diag", true, "diagnostics", { text = text })
end

function handlers.reboot(id)
    reply(id, "reboot", true, "rebooting")
    sleep(1)
    os.reboot()
end

function handlers.stop(id)
    reply(id, "stop", true, "already idle")
end

local seen = {}

function idle.handle(id, message, protocol)
    if protocol ~= proto() or not forMe(message) then return false end
    local command = message.command
    local handler = handlers[command]
    rednet.send(id, { type = "ack", id = os.getComputerID(), command = command, ok = handler ~= nil }, proto())
    if not handler then return true end
    if message.seq then
        local key = id .. ":" .. tostring(message.seq)
        if seen[key] then return true end
        seen[key] = true
    end
    if command ~= "status" then log.write("remote %s from %d", command, id) end
    handler(id, message)
    return true
end

return idle
