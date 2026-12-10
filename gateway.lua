local timeOk, timeConfig = pcall(dofile, "/config.lua")
local function localDate(format)
    if timeOk and type(timeConfig) == "table" and type(timeConfig.date) == "function" then return timeConfig.date(format) end
    return os.date("!" .. format, math.floor(os.epoch("local") / 1000))
end
local BASES = { turtle = "stripminer", reactor = "reactor", fusion = "fusion", matrix = "matrix", display = "display", me = "me" }
local KINDS = { "reactor", "fusion", "matrix", "me", "turtle", "display" }
local PREFIX = "gateway."
local SERVER = "https://ntfy.sh"
local OFFLINE = { turtle = 180, reactor = 30, fusion = 30, matrix = 30, me = 60, display = 300 }
local LONG_COMMANDS = { log = 30, move = 120, gotoy = 300, update = 30, unload = 30, refuel = 30, find = 30, craft = 20, diag = 30, laser = 20, ignite = 20 }
local ALWAYS_WAIT = { log = true, ores = true, config = true, diag = true }
local POSITIONAL = {
    set = { "key", "value" }, move = { "dir", "count" }, setpos = { "x", "y", "z", "facing" },
    watch = { "name" }, unwatch = { "name" }, stock = { "name", "min", "batch" }, craft = { "name", "count" },
    fuel = { "keep", "item" },
}
local TEXT_FIELDS = { name = true, find = true, chest = true, watch = true, unwatch = true }
local MAX_AGE = 300
local DAILY_LIMIT = 250
local RESERVE = 30
local MESSAGE_BYTES = 3800
local UPDATE_CHECK = 1800
local GRACE = 30
local BATCH_SECONDS = 150
local FACINGS = { [0] = "N", [1] = "E", [2] = "S", [3] = "W" }
local DISPLAY_COMMANDS = { status = true, update = true, reboot = true, name = true, diag = true }

local version = "?"
if fs.exists("/config.lua") then
    local ok, config = pcall(dofile, "/config.lua")
    if ok and type(config) == "table" then version = tostring(config.version) end
end

local function loadConfig()
    local ok, config = pcall(dofile, "/config.lua")
    if ok and type(config) == "table" then return config end
    return nil
end

local function selfUpdate(force)
    local config = loadConfig()
    if not config or type(config.selfUpdate) ~= "function" then return nil, "config.lua missing or outdated" end
    return config.selfUpdate("gateway", force)
end

if selfUpdate(false) then
    os.reboot()
end

if not http or not http.websocket then
    print("The HTTP API or websockets are disabled on this server.")
    return
end

local modemSide
for _, name in ipairs(peripheral.getNames()) do
    if peripheral.getType(name) == "modem" and peripheral.call(name, "isWireless") then
        modemSide = name
        break
    end
end
if not modemSide then
    print("No wireless or ender modem found.")
    return
end
rednet.open(modemSide)

if settings.get("strip.group") == nil then
    print("Group (like a password, empty = public):")
    write("> ")
    settings.set("strip.group", read() or "")
    settings.save()
end

math.randomseed(os.epoch("utc") + os.getComputerID() * 7919)

local function protocolOf(kind)
    local group = settings.get("strip.group")
    local base = BASES[kind]
    if type(group) == "string" and group ~= "" then return base .. ":" .. group end
    return base
end

local function kindOf(protocol)
    for kind in pairs(BASES) do
        if protocolOf(kind) == protocol then return kind end
    end
    return nil
end

local function randomTopic()
    local chars = "abcdefghijkmnpqrstuvwxyz23456789"
    local parts = { "cc-" }
    for _ = 1, 20 do
        local i = math.random(1, #chars)
        parts[#parts + 1] = chars:sub(i, i)
    end
    return table.concat(parts)
end

local function topic()
    local value = settings.get(PREFIX .. "topic")
    if type(value) ~= "string" or value == "" then
        value = randomTopic()
        settings.set(PREFIX .. "topic", value)
        settings.save()
    end
    return value
end

local function server()
    local value = settings.get(PREFIX .. "server")
    if type(value) ~= "string" or value == "" then return SERVER end
    return (value:gsub("/+$", ""))
end

local function token()
    local value = settings.get(PREFIX .. "token")
    if type(value) == "string" and value ~= "" then return value end
    return nil
end

local function dailyLimit()
    if server() == SERVER then return DAILY_LIMIT end
    return nil
end

local function authHeaders(headers)
    headers = headers or {}
    if token() then headers["Authorization"] = "Bearer " .. token() end
    return headers
end

local function alertsOn()
    return settings.get(PREFIX .. "alerts") ~= false
end

local function today()
    return os.date("!%Y-%m-%d")
end

local function sentToday()
    local value = settings.get(PREFIX .. "sent")
    if type(value) == "table" and value.day == today() then return tonumber(value.count) or 0 end
    return 0
end

local function countSent()
    settings.set(PREFIX .. "sent", { day = today(), count = sentToday() + 1 })
    settings.save()
end

local devices = {}
local jobs = {}
local batches = {}
local outbox = {}
local inbox = {}
local logLines = {}
local alertState = {}
local recentCommands = {}
local connection = "starting"
local socket
local resumeFrom
local seenIds, seenCount = {}, 0
local sending = false
local rebootWhenSent = false
local started = os.clock()

local function short(value)
    if type(value) ~= "number" then return "?" end
    local abs = math.abs(value)
    if abs >= 1e12 then return ("%.1fT"):format(value / 1e12) end
    if abs >= 1e9 then return ("%.1fG"):format(value / 1e9) end
    if abs >= 1e6 then return ("%.1fM"):format(value / 1e6) end
    if abs >= 1e4 then return ("%.0fk"):format(value / 1e3) end
    if value == math.floor(value) then return ("%d"):format(value) end
    return ("%.1f"):format(value)
end

local function pct(value)
    if type(value) ~= "number" then return "?" end
    return ("%d%%"):format(math.floor(value * 100 + 0.5))
end

local function serialize(value)
    local ok, text = pcall(textutils.serialize, value, { compact = true })
    if ok then return text end
    return tostring(value)
end

local function draw()
    local w, h = term.getSize()
    term.setBackgroundColor(colors.black)
    term.clear()
    term.setCursorPos(1, 1)
    term.setTextColor(colors.yellow)
    term.write(("Web gateway v%s"):format(version))
    term.setCursorPos(1, 2)
    term.setTextColor(colors.white)
    term.write(("%s/%s%s"):format((server():gsub("^https?://", "")), topic(), token() and " (token)" or ""))
    term.setCursorPos(1, 3)
    term.setTextColor(connection == "connected" and colors.lime or colors.orange)
    term.write(("%s, sent today %d%s, alerts %s"):format(connection, sentToday(), dailyLimit() and ("/" .. dailyLimit()) or "", alertsOn() and "on" or "off"))
    term.setTextColor(colors.lightGray)
    local y = h - 1
    for i = 1, #logLines do
        if y < 5 then break end
        term.setCursorPos(1, y)
        term.write(logLines[i]:sub(1, w))
        y = y - 1
    end
    term.setCursorPos(1, h)
    term.setTextColor(colors.gray)
    term.write(("S server T topic A alerts U update Q quit"):sub(1, w))
end

local LOG_FILE = "/gateway.log"
local LOG_LIMIT = 60000

local function writeLog(text)
    if fs.exists(LOG_FILE) and fs.getSize(LOG_FILE) > LOG_LIMIT then
        if fs.exists(LOG_FILE .. ".old") then fs.delete(LOG_FILE .. ".old") end
        fs.move(LOG_FILE, LOG_FILE .. ".old")
    end
    local file = fs.open(LOG_FILE, "a")
    if file then
        file.writeLine(localDate("%Y-%m-%d %H:%M:%S ") .. tostring(text))
        file.close()
    end
end

local function addLine(text)
    table.insert(logLines, 1, localDate("%H:%M ") .. tostring(text))
    while #logLines > 100 do table.remove(logLines) end
    pcall(writeLog, text)
    os.queueEvent("gateway_redraw")
end

local function logTail(limit)
    local parts = {}
    for _, path in ipairs({ LOG_FILE .. ".old", LOG_FILE }) do
        if fs.exists(path) then
            local file = fs.open(path, "r")
            if file then
                parts[#parts + 1] = file.readAll() or ""
                file.close()
            end
        end
    end
    local text = table.concat(parts)
    if #text > limit then text = text:sub(#text - limit + 1) end
    return text
end

local function publish(body, title, priority, extra)
    extra = extra or {}
    local urgent = (priority or 3) >= 5 or extra.answer
    local limit = dailyLimit() and dailyLimit() - (urgent and 5 or RESERVE)
    if limit and sentToday() + #outbox >= limit then
        addLine("not sent, ntfy daily limit: " .. tostring(title))
        return false
    end
    body = tostring(body or "")
    if not extra.filename and #body > MESSAGE_BYTES then body = body:sub(1, MESSAGE_BYTES - 12) .. "\n... (cut)" end
    outbox[#outbox + 1] = { body = body, title = title, priority = priority, filename = extra.filename, message = extra.message }
    os.queueEvent("gateway_publish")
    return true
end

local function request(url, body, headers, method)
    local ok, err = http.request({ url = url, body = body, headers = headers, method = method })
    if not ok then return false, tostring(err) end
    while true do
        local event, eventUrl, a, b = os.pullEvent()
        if event == "http_success" and eventUrl == url then
            a.close()
            return true
        elseif event == "http_failure" and eventUrl == url then
            local code = b and b.getResponseCode and b.getResponseCode()
            if b then b.close() end
            return false, tostring(a) .. (code and (" " .. code) or "")
        end
    end
end

local function publishLoop()
    while true do
        if #outbox == 0 then
            os.pullEvent("gateway_publish")
        else
            local item = table.remove(outbox, 1)
            sending = true
            local headers = authHeaders({ ["Tags"] = "gateway", ["Title"] = tostring(item.title or "gateway") })
            if item.priority then headers["Priority"] = tostring(item.priority) end
            if item.filename then
                headers["Filename"] = item.filename
                if item.message then headers["Message"] = item.message end
            end
            local ok, err = request(server() .. "/" .. topic(), item.body, headers, item.filename and "PUT" or "POST")
            sending = false
            if ok then
                countSent()
                addLine("sent: " .. tostring(item.title))
            else
                addLine("send failed: " .. tostring(err))
                if item.filename and item.fallback ~= false then
                    local config = loadConfig()
                    if config and type(config.pasteText) == "function" then
                        local pasted, code = config.pasteText(item.body, "gateway")
                        if pasted then publish("ntfy upload failed, pastebin code " .. code, item.title, nil, { answer = true }) end
                    end
                end
                if tostring(err):find("429", 1, true) then sleep(30) else sleep(2) end
            end
            os.queueEvent("gateway_redraw")
        end
    end
end

local function nameOf(id)
    local entry = devices[id]
    return (entry and entry.status.label) or ("#" .. id)
end

local function versionParts(value)
    local parts = {}
    for part in tostring(value):gmatch("%d+") do parts[#parts + 1] = tonumber(part) end
    return parts
end

local function outdated(status)
    if version == "?" or not status.version then return false end
    local a, b = versionParts(status.version), versionParts(version)
    for i = 1, math.max(#a, #b) do
        local x, y = a[i] or 0, b[i] or 0
        if x ~= y then return x < y end
    end
    return false
end

local function quietOf(entry)
    return os.clock() - entry.seen
end

local function stateText(id)
    local entry = devices[id]
    local status = entry.status
    local quiet = quietOf(entry)
    if quiet > OFFLINE[entry.kind] then return ("no signal %dm"):format(math.floor(quiet / 60)) end
    if entry.kind == "turtle" then
        if status.phase == "chest_full" then return "chest full" end
        if status.phase == "waiting" then return "out of fuel" end
        return tostring(status.phase or "?"):gsub("_", " ") .. (status.saved and " (saved run)" or "")
    elseif entry.kind == "display" then
        return tostring(status.program or "display") .. (status.view and (" " .. tostring(status.view)) or "")
    end
    return tostring(status.state or "?")
end

local function worldText(world)
    if type(world) ~= "table" then return "pos unknown" end
    return ("%s %s %s %s"):format(tostring(world.x), tostring(world.y), tostring(world.z), FACINGS[world.facing] or "?")
end

local function deviceLine(id)
    local entry = devices[id]
    local status = entry.status
    local who = status.label and (nameOf(id) .. " #" .. id) or ("#" .. id)
    local head = ("%s%s: %s"):format(outdated(status) and "*" or "", who, stateText(id))
    if entry.kind == "turtle" then
        local stats = type(status.stats) == "table" and status.stats or {}
        return ("%s, fuel %s, ores %s, %s"):format(head, short(status.fuel), short(stats.ores), worldText(status.world))
    elseif entry.kind == "reactor" then
        local reactor = type(status.reactor) == "table" and status.reactor or {}
        local turbine = type(status.turbine) == "table" and status.turbine or {}
        return ("%s, burn %s mB/t, %sK, damage %s%%, turbine %s, %s FE/t"):format(head, short(reactor.actual or reactor.burn), short(reactor.temp),
            short(reactor.damage), pct(turbine.energy), short(turbine.production))
    elseif entry.kind == "fusion" then
        local fusion = type(status.fusion) == "table" and status.fusion or {}
        local turbine = type(status.turbine) == "table" and status.turbine or {}
        local power = turbine.online and turbine.production or fusion.production
        local laser = type(status.laser) == "table" and status.laser or {}
        return ("%s, injection %s, plasma %sK, fuel D %s T %s DT %s, %s FE/t%s"):format(head, short(fusion.injection), short(fusion.plasma),
            pct(fusion.deuterium), pct(fusion.tritium), pct(fusion.dtFuel), short(power), laser.online and (", laser " .. pct(laser.filled)) or "")
    elseif entry.kind == "matrix" then
        local m = type(status.matrix) == "table" and status.matrix or {}
        return ("%s, %s (%s FE), in %s out %s FE/t"):format(head, pct(m.energy), short(m.stored), short(m.input), short(m.output))
    elseif entry.kind == "me" then
        local storage = type(status.storage) == "table" and status.storage or {}
        local chest = type(status.chest) == "table" and status.chest or {}
        local chestText = chest.name and (", chest %s fuel %s/%s"):format(chest.name, short(chest.fuel), short(chest.keep)) or ""
        return ("%s, items %s/%s%s"):format(head, short(storage.itemsUsed), short(storage.itemsTotal), chestText)
    end
    return ("%s v%s"):format(head, tostring(status.version))
end

local function sortedIds()
    local ids = {}
    for _, kind in ipairs(KINDS) do
        local list = {}
        for id, entry in pairs(devices) do
            if entry.kind == kind then list[#list + 1] = id end
        end
        table.sort(list, function(a, b) return nameOf(a) < nameOf(b) end)
        for _, id in ipairs(list) do ids[#ids + 1] = id end
    end
    return ids
end

local function eventLines(status, lines, count)
    if type(status.events) ~= "table" then return end
    for i = 1, math.min(count, #status.events) do
        local event = status.events[i]
        if type(event) == "table" then lines[#lines + 1] = ("  %s %s"):format(tostring(event.t or ""), tostring(event.text)) end
    end
end

local function matrixLine(status, lines)
    local m = status.matrix
    if type(m) ~= "table" or not m.online then return end
    lines[#lines + 1] = ("battery %s (%s of %s FE), in %s FE/t, out %s FE/t, %s cells, %s providers (max %s FE/t)"):format(pct(m.energy), short(m.stored),
        short(m.capacity), short(m.input), short(m.output), short(m.cells), short(m.providers), short(m.transferCap))
end

local function detailText(id)
    local entry = devices[id]
    local status = entry.status
    local lines = { deviceLine(id), ("version %s, last status %ds ago"):format(tostring(status.version), math.floor(quietOf(entry))) }
    if entry.kind == "turtle" then
        lines[#lines + 1] = ("mode %s, targets %s, position %s, branch %s"):format(tostring(status.mode), tostring(status.targets ~= "" and status.targets or "all"),
            tostring(status.position), tostring(status.branch))
        local stats = type(status.stats) == "table" and status.stats or {}
        lines[#lines + 1] = ("this run: %s min, ores %s, moves %s, scans %s, unloads %s, fuel taken %s"):format(tostring(stats.minutes), short(stats.ores),
            short(stats.moves), short(stats.scans), short(stats.unloads), short(stats.fuelTaken))
    elseif entry.kind == "reactor" then
        local reactor = type(status.reactor) == "table" and status.reactor or {}
        local boiler = type(status.boiler) == "table" and status.boiler or {}
        local turbine = type(status.turbine) == "table" and status.turbine or {}
        if status.detail then lines[#lines + 1] = tostring(status.detail) end
        lines[#lines + 1] = ("mode %s, auto restart %s"):format(tostring(status.mode), tostring(status.autoRestart))
        lines[#lines + 1] = ("burn %s of %s mB/t (set %s), fuel %s, coolant %s, heated %s, waste %s"):format(short(reactor.actual), short(reactor.maxBurn),
            short(reactor.burn), pct(reactor.fuel), pct(reactor.coolant), pct(reactor.heated), pct(reactor.waste))
        lines[#lines + 1] = ("boiler %s of %s mB/t, water %s, steam %s"):format(short(boiler.boil), short(boiler.maxBoil), pct(boiler.water), pct(boiler.steam))
        lines[#lines + 1] = ("turbine %s of %s FE/t, energy %s (%s), steam %s"):format(short(turbine.production), short(turbine.maxProduction),
            pct(turbine.energy), short(turbine.stored), pct(turbine.steam))
        matrixLine(status, lines)
        lines[#lines + 1] = "events:"
        eventLines(status, lines, 8)
    elseif entry.kind == "fusion" then
        local fusion = type(status.fusion) == "table" and status.fusion or {}
        local turbine = type(status.turbine) == "table" and status.turbine or {}
        if status.detail then lines[#lines + 1] = tostring(status.detail) end
        lines[#lines + 1] = ("injection %s (target %s, minimum %s), save fuel %s%s"):format(short(fusion.injection), short(status.target),
            short(fusion.minInjection), status.saveFuel and "on" or "off", status.throttled and " (saving now)" or "")
        lines[#lines + 1] = ("plasma %sK (ignition %sK, max %sK), case %sK, %s"):format(short(fusion.plasma), short(fusion.ignition),
            short(fusion.maxPlasma), short(fusion.case), fusion.cooled and ("water cooled, water " .. pct(fusion.water) .. " steam " .. pct(fusion.steam)) or "air cooled")
        local hohlraum = not fusion.hohlraum and "none" or (fusion.hohlraumFull and "full" or ("with " .. short(fusion.hohlraumFuel) .. " fuel, not full"))
        lines[#lines + 1] = ("fuel deuterium %s, tritium %s, DT %s, hohlraum %s"):format(pct(fusion.deuterium), pct(fusion.tritium), pct(fusion.dtFuel), hohlraum)
        lines[#lines + 1] = ("production %s FE/t, energy %s (%s)"):format(short(fusion.production), pct(fusion.energy), short(fusion.stored))
        local laser = type(status.laser) == "table" and status.laser or {}
        if laser.online then
            lines[#lines + 1] = ("laser %s (%s of %s FE), fires from %s FE, redstone control %s"):format(pct(laser.filled), short(laser.energy),
                short(laser.maxEnergy), short(laser.minThreshold), tostring(laser.redstone))
        end
        if turbine.online then
            lines[#lines + 1] = ("turbine %s of %s FE/t, energy %s, steam %s"):format(short(turbine.production), short(turbine.maxProduction),
                pct(turbine.energy), pct(turbine.steam))
        end
        matrixLine(status, lines)
        lines[#lines + 1] = "events:"
        eventLines(status, lines, 8)
    elseif entry.kind == "matrix" then
        if status.detail then lines[#lines + 1] = tostring(status.detail) end
        matrixLine(status, lines)
        local m = type(status.matrix) == "table" and status.matrix or {}
        lines[#lines + 1] = ("size %sx%sx%s, warn below %s"):format(tostring(m.width), tostring(m.length), tostring(m.height), pct(status.lowWarn))
        lines[#lines + 1] = "events:"
        eventLines(status, lines, 8)
    elseif entry.kind == "me" then
        local storage = type(status.storage) == "table" and status.storage or {}
        lines[#lines + 1] = ("energy %s/%s AE, use %s, in %s AE/t, CPUs %s (%s busy)"):format(short(storage.energy), short(storage.energyMax),
            short(storage.energyUse), short(storage.energyIn), short(storage.cpus), short(storage.cpusBusy))
        lines[#lines + 1] = ("%s types, %s items"):format(short(status.types), short(status.totalItems))
        local chest = type(status.chest) == "table" and status.chest or {}
        if chest.name then
            lines[#lines + 1] = ("turtle chest %s: fuel %s/%s, imported %s, fuel sent %s%s"):format(chest.name, short(chest.fuel), short(chest.keep),
                short(chest.imported), short(chest.exported), chest.err and (", problem: " .. chest.err) or "")
        elseif chest.note then
            lines[#lines + 1] = "turtle chest: " .. tostring(chest.note)
        end
        if type(status.items) == "table" and #status.items > 0 then
            lines[#lines + 1] = "watched:"
            for _, item in ipairs(status.items) do
                lines[#lines + 1] = ("  %s %s%s"):format(tostring(item.display or item.name), short(item.amount), item.min and (" min " .. short(item.min)) or "")
            end
        end
        lines[#lines + 1] = "events:"
        eventLines(status, lines, 8)
    end
    return table.concat(lines, "\n")
end

local function remember(id, message, kind)
    if type(message) ~= "table" or message.type ~= "status" then return end
    if kind == "turtle" or message.kind == kind then
        devices[id] = { kind = kind, status = message, seen = os.clock() }
    end
end

local function finish(job, ok, text, data)
    if job.state == "done" or job.state == "failed" then return end
    job.state = ok and "done" or "failed"
    job.result = tostring(text)
    job.data = data
    job.finished = os.clock()
    rednet.send(job.id, { type = "command", command = "status" }, job.protocol)
    if job.done then job.done(job) end
end

local function startJob(id, command, extra, done)
    local kind = devices[id] and devices[id].kind or "turtle"
    local job = {
        id = id,
        command = command,
        kind = kind,
        message = { type = "command", command = command, target = id, seq = math.random(1, 2 ^ 30) },
        protocol = protocolOf(kind),
        state = "sending",
        deadline = os.clock() + 180,
        lastSend = os.clock(),
        done = done,
    }
    for k, v in pairs(extra or {}) do job.message[k] = v end
    jobs[#jobs + 1] = job
    rednet.send(id, job.message, job.protocol)
    return job
end

local function onReply(sender, reply)
    if type(reply) ~= "table" then return end
    for _, job in ipairs(jobs) do
        if job.id == sender and (job.state == "sending" or job.state == "running") then
            if reply.type == "ack" and reply.command == job.command and job.state == "sending" then
                local entry = devices[sender]
                local mining = job.kind == "turtle" and entry and entry.status.phase ~= "idle"
                if reply.ok == false then
                    finish(job, false, mining and "not possible while mining, stop it first" or "the device does not know this command")
                elseif mining and not ALWAYS_WAIT[job.command] then
                    finish(job, true, "received, acting now")
                else
                    job.state = "running"
                    job.deadline = os.clock() + (LONG_COMMANDS[job.command] or 8)
                end
            elseif reply.type == "result" and reply.command == job.command then
                finish(job, reply.ok ~= false, reply.message or "done", reply)
            end
        end
    end
end

local function jobTick()
    local now = os.clock()
    for _, job in ipairs(jobs) do
        if job.state == "sending" and now - job.lastSend >= 0.5 then
            rednet.send(job.id, job.message, job.protocol)
            job.lastSend = now
        end
        if (job.state == "sending" or job.state == "running") and now > job.deadline then
            if job.state == "sending" then
                finish(job, false, "no answer")
            else
                finish(job, true, "no result yet, check its status")
            end
        end
    end
    for i = #jobs, 1, -1 do
        if jobs[i].finished and now - jobs[i].finished > 5 then table.remove(jobs, i) end
    end
end

local function resultText(job)
    local lines = { (job.state == "done" and "" or "FAILED: ") .. job.result }
    local data = job.data
    if type(data) ~= "table" then return lines[1] end
    if type(data.results) == "table" then
        for _, item in ipairs(data.results) do
            if type(item) == "table" then
                lines[#lines + 1] = ("%s %s %s"):format(tostring(item.name), tostring(item.display or item.displayName or ""), short(item.amount or item.count))
            end
        end
    else
        local extra = {}
        for key, value in pairs(data) do
            if key ~= "type" and key ~= "id" and key ~= "command" and key ~= "ok" and key ~= "message" and key ~= "seq" and key ~= "target" then extra[key] = value end
        end
        if next(extra) then lines[#lines + 1] = serialize(extra) end
    end
    return table.concat(lines, "\n")
end

local function finishBatch(batch)
    for i, other in ipairs(batches) do
        if other == batch then table.remove(batches, i) break end
    end
    batch.complete(batch)
end

local function checkBatches(force)
    for i = #batches, 1, -1 do
        local batch = batches[i]
        local open = 0
        for _, job in pairs(batch.jobs) do
            if job.state == "sending" or job.state == "running" then open = open + 1 end
        end
        if open == 0 or force or os.clock() - batch.started > BATCH_SECONDS then finishBatch(batch) end
    end
end

local function runBatch(ids, command, complete)
    local batch = { ids = ids, jobs = {}, started = os.clock(), complete = complete }
    for _, id in ipairs(ids) do
        batch.jobs[id] = startJob(id, command, nil, function() checkBatches() end)
    end
    batches[#batches + 1] = batch
    if #ids == 0 then checkBatches() end
    return batch
end

local function ownDiag()
    local config = loadConfig()
    if not config or type(config.diagText) ~= "function" then return "===== gateway: config.lua outdated =====" end
    return config.diagText("gateway", {
        { "gateway", function()
            return ("server %s, topic set (%d chars), token %s, %s, sent today %d, alerts %s, outbox %d"):format(server(), #topic(), token() and "set" or "none", connection, sentToday(),
                tostring(alertsOn()), #outbox)
        end },
        { "devices", function()
            local lines = {}
            for _, id in ipairs(sortedIds()) do lines[#lines + 1] = deviceLine(id) end
            return lines
        end },
        { "/gateway.log (end)", function() return logTail(8000) end },
    })
end

local function collectDiag(answer)
    local ids = sortedIds()
    answer(("collecting diagnostics from %d devices, mining turtles answer at their next check-in"):format(#ids))
    runBatch(ids, "diag", function(batch)
        local parts = { ownDiag() }
        local answered = 0
        for _, id in ipairs(ids) do
            local job = batch.jobs[id]
            local data = job.data
            if job.state == "done" and type(data) == "table" and type(data.text) == "string" then
                parts[#parts + 1] = data.text
                answered = answered + 1
            else
                parts[#parts + 1] = ("===== %s #%d: no diagnostics (%s) =====\nlast status %s"):format(nameOf(id), id,
                    tostring(job.result or job.state), serialize(devices[id] and devices[id].status))
            end
        end
        publish(table.concat(parts, "\n\n"), "Diagnostics", nil, {
            filename = "diag.txt", answer = true,
            message = ("diagnostics, %d of %d devices answered"):format(answered, #ids),
        })
    end)
end

local function updateAll(answer)
    local ids = {}
    for _, id in ipairs(sortedIds()) do
        if outdated(devices[id].status) and quietOf(devices[id]) < OFFLINE[devices[id].kind] then ids[#ids + 1] = id end
    end
    if #ids == 0 then return answer("all devices have v" .. version) end
    answer(("updating %d devices to v%s"):format(#ids, version))
    runBatch(ids, "update", function(batch)
        local lines = {}
        for _, id in ipairs(ids) do
            local job = batch.jobs[id]
            lines[#lines + 1] = ("%s: %s"):format(nameOf(id), job.result or job.state)
        end
        publish(table.concat(lines, "\n"), "Update", nil, { answer = true })
    end)
end

local function findDevice(text)
    local lower = text:lower()
    local best, bestLength
    for id, entry in pairs(devices) do
        local label = entry.status.label
        if type(label) == "string" and label ~= "" then
            local name = label:lower()
            if (lower == name or lower:sub(1, #name + 1) == name .. " ") and (not bestLength or #name > bestLength) then
                best, bestLength = id, #name
            end
        end
    end
    if best then return best, text:sub(bestLength + 2) end
    local token, rest = text:match("^#?(%d+)%s*(.*)$")
    local id = tonumber(token)
    if id and devices[id] then return id, rest end
    return nil
end

local function parseValue(text)
    if text == "true" or text == "on" then return true end
    if text == "false" or text == "off" then return false end
    return tonumber(text) or text
end

local function parseArgs(command, text)
    local fields, positional = {}, {}
    for token in text:gmatch("%S+") do
        local key, value = token:match("^([%a_][%w_]*)=(.*)$")
        if key then fields[key] = value else positional[#positional + 1] = token end
    end
    local keys = POSITIONAL[command] or { "value" }
    for i, key in ipairs(keys) do
        if positional[i] then
            fields[key] = i == #keys and table.concat(positional, " ", i) or positional[i]
        end
    end
    for key, value in pairs(fields) do
        if command == "set" and key == "value" then
            fields[key] = parseValue(value)
        elseif not (TEXT_FIELDS[command] and key == "value") and key ~= "name" and key ~= "item" and key ~= "key" and key ~= "dir" then
            fields[key] = tonumber(value) or parseValue(value)
        end
    end
    return fields
end

local HELP = table.concat({
    "list: all devices",
    "status <device>: details, raw <device>: full status as file",
    "<device> <command> [args]: device is a name or #id",
    "diag: diagnostics of all devices as file, log: gateway log as file",
    "update: update outdated devices",
    "alerts on|off, alerts test: sends a test alarm",
    "Turtle: start [aside=<n>] (n blocks to the right first, negative = left), resume, pause, stop, home, unload, refuel, move <dir> <n>, gotoy <y>, set <key> <value>, config, log, update, reboot, name <new>",
    "Fission: start, stop, scram, burn <mB/t>, set <key> <value>, config, log, update, reboot",
    "Matrix: set lowWarn <percent>, config, log, update, reboot",
    "Fusion: start, stop, injection <n> (even, 0 to 98), laser [force] (fires until it is ignited), set <key> <value>, config, log, update, reboot",
    "ME: find <text>, watch <item>, unwatch <item>, stock <item> <min> [batch], craft <item> <count>, chest <side>, fuel <keep> [item], log, update, reboot",
    "Display: view turtles|fission|me, update, reboot, name <new>",
    "Args can also be key=value. JSON like {\"target\":4,\"command\":\"burn\",\"value\":10} is sent as it is.",
}, "\n")

local function runText(text)
    text = text:gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" then return end
    addLine("> " .. text)
    recentCommands[#recentCommands + 1] = { t = localDate("%H:%M"), text = text }
    while #recentCommands > 40 do table.remove(recentCommands, 1) end
    local function answer(body, title)
        addLine("< " .. tostring(body):match("^[^\n]*"))
        publish(body, title or text:sub(1, 60), nil, { answer = true })
    end
    if text:sub(1, 1) == "{" then
        local ok, data = pcall(textutils.unserialiseJSON, text)
        if not ok or type(data) ~= "table" or type(data.command) ~= "string" then return answer("invalid JSON command") end
        local id = tonumber(data.target)
        if not id and type(data.target) == "string" then id = findDevice(data.target) end
        if not id or not devices[id] then return answer("unknown target " .. tostring(data.target)) end
        local extra = {}
        for key, value in pairs(data) do
            if key ~= "target" and key ~= "command" then extra[key] = value end
        end
        startJob(id, data.command, extra, function(job) answer(resultText(job), nameOf(id) .. " " .. data.command) end)
        return
    end
    local first, rest = text:match("^(%S+)%s*(.*)$")
    first = first:lower()
    if first == "help" then return answer(HELP, "Help") end
    if first == "list" or first == "ls" then
        local lines = {}
        for _, id in ipairs(sortedIds()) do lines[#lines + 1] = deviceLine(id) end
        if #lines == 0 then lines[1] = "no devices seen yet" end
        lines[#lines + 1] = ("gateway v%s, sent today %d%s"):format(version, sentToday(), dailyLimit() and ("/" .. dailyLimit()) or "")
        return answer(table.concat(lines, "\n"), "Devices")
    end
    if first == "status" or first == "raw" then
        local id = findDevice(rest)
        if not id then return answer("unknown device " .. rest) end
        if first == "raw" then
            return publish(serialize(devices[id].status), nameOf(id) .. " raw", nil, { answer = true, filename = "status.txt", message = nameOf(id) .. " status" })
        end
        return answer(detailText(id), nameOf(id))
    end
    if first == "diag" then return collectDiag(answer) end
    if first == "log" and rest == "" then
        return publish(logTail(LOG_LIMIT), "Gateway log", nil, { answer = true, filename = "gateway.log", message = "gateway log" })
    end
    if first == "update" and rest == "" then
        local updated, info = selfUpdate(true)
        if updated then
            settings.set(PREFIX .. "updateAll", true)
            settings.save()
            answer("gateway updated to v" .. tostring(info) .. ", rebooting, then updating the devices")
            rebootWhenSent = true
            return
        end
        return updateAll(answer)
    end
    if first == "alerts" then
        if rest == "test" then
            publish("Test alarm from the gateway, alarms reach you.", "Alert test", 5)
            return answer("test alarm sent with priority 5")
        end
        if rest == "on" or rest == "off" then
            settings.set(PREFIX .. "alerts", rest == "on")
            settings.save()
        end
        return answer("alerts " .. (alertsOn() and "on" or "off"))
    end
    local id, commandText = findDevice(text)
    if not id then return answer("unknown device or command, send help") end
    local command, args = commandText:match("^(%S+)%s*(.*)$")
    if not command then return answer(detailText(id), nameOf(id)) end
    command = command:lower()
    startJob(id, command, parseArgs(command, args), function(job) answer(resultText(job), nameOf(id) .. " " .. command) end)
end

local function problemOf(id)
    local entry = devices[id]
    local status = entry.status
    if entry.kind == "display" then return nil end
    if quietOf(entry) > OFFLINE[entry.kind] then
        if entry.kind == "turtle" and (status.phase == "idle" or status.phase == "done") then return nil end
        return "no signal", (entry.kind == "reactor" or entry.kind == "fusion") and 4 or 3
    end
    if entry.kind == "turtle" then
        if status.phase == "chest_full" then return "chest full", 4 end
        if status.phase == "waiting" then return "out of fuel", 4 end
    elseif entry.kind == "reactor" then
        if status.stateColor == colors.red then return tostring(status.state), 5 end
    elseif entry.kind == "fusion" or entry.kind == "matrix" then
        if status.stateColor == colors.red then return tostring(status.state), 4 end
        if status.stateColor == colors.orange then return tostring(status.state), 3 end
    elseif entry.kind == "me" then
        if status.stateColor == colors.red then return tostring(status.state), 4 end
        if status.stateColor == colors.orange then return tostring(status.state), 3 end
    end
    return nil
end

local function checkAlerts()
    if not alertsOn() or os.clock() - started < GRACE then return end
    local now = os.clock()
    for id in pairs(devices) do
        local problem, priority = problemOf(id)
        local state = alertState[id] or {}
        alertState[id] = state
        if problem then
            state.clearSince = nil
            local gap = priority >= 5 and 20 or 120
            if problem ~= state.sent and (not state.sentAt or now - state.sentAt > gap) then
                if publish(nameOf(id) .. ": " .. problem, "Alert " .. nameOf(id), priority) then
                    state.sent, state.sentAt = problem, now
                end
            end
        elseif state.sent then
            state.clearSince = state.clearSince or now
            if now - state.clearSince > 60 then
                publish(("%s is fine again (was: %s)"):format(nameOf(id), state.sent), nameOf(id) .. " ok", 2)
                state.sent, state.sentAt, state.clearSince = nil, now, nil
            end
        end
    end
end

local monitorName, monitorWindow

local function monitorState(id)
    local entry = devices[id]
    local status = entry.status
    local problem, priority = problemOf(id)
    if problem then return problem, priority >= 4 and colors.red or colors.orange end
    if entry.kind == "display" then
        return tostring(status.view or status.program or "display"), colors.lightGray
    end
    if entry.kind == "turtle" and quietOf(entry) > OFFLINE.turtle then return stateText(id), colors.lightGray end
    local text = stateText(id):lower()
    if entry.kind == "reactor" then
        local reactor = type(status.reactor) == "table" and status.reactor or {}
        local burn = tonumber(reactor.actual or reactor.burn) or 0
        if burn > 0 then text = text .. " " .. short(burn) end
    elseif entry.kind == "fusion" then
        local fusion = type(status.fusion) == "table" and status.fusion or {}
        local injection = tonumber(fusion.injection) or 0
        if injection > 0 then text = text .. " " .. short(injection) end
    end
    local color = colors.lime
    if status.stateColor == colors.orange or status.stateColor == colors.yellow then color = colors.yellow end
    if status.stateColor == colors.lightGray or status.stateColor == colors.gray then color = colors.lightGray end
    if entry.kind == "turtle" and status.phase ~= "mining" and status.phase ~= "returning" then color = colors.yellow end
    return text, color
end

local function drawMonitor()
    local monitor = peripheral.find("monitor")
    if not monitor then
        monitorName, monitorWindow = nil, nil
        return
    end
    local name = peripheral.getName(monitor)
    if name ~= monitorName or not monitorWindow then
        monitor.setTextScale(0.5)
        local mw, mh = monitor.getSize()
        monitorName, monitorWindow = name, window.create(monitor, 1, 1, mw, mh, true)
    end
    local win = monitorWindow
    local color = monitor.isColor()
    local function c(value) return color and value or colors.white end
    local w, h = win.getSize()
    win.setVisible(false)
    win.setBackgroundColor(colors.black)
    win.clear()
    local y = 0
    local function put(text, fg, bg)
        y = y + 1
        if y > h then return end
        win.setCursorPos(1, y)
        win.setBackgroundColor(bg and c(bg) or colors.black)
        win.setTextColor(c(fg or colors.white))
        win.clearLine()
        win.write(tostring(text):sub(1, w))
    end
    local online = connection == "connected"
    put(" Gateway", colors.black, online and colors.lime or colors.red)
    put(" " .. connection, online and colors.lime or colors.orange)
    put((" v%s"):format(version), colors.lightGray)
    put((" sent %d%s"):format(sentToday(), dailyLimit() and ("/" .. dailyLimit()) or ""), colors.lightGray)
    put(" alerts " .. (alertsOn() and "on" or "off"), alertsOn() and colors.lightGray or colors.orange)
    y = y + 1
    put(" Devices", colors.black, colors.lightGray)
    local ids = sortedIds()
    local twoLines = 8 + #ids * 2 + 3 <= h
    for _, id in ipairs(ids) do
        local text, stateColor = monitorState(id)
        local label = (outdated(devices[id].status) and "*" or "") .. nameOf(id)
        if twoLines then
            put(" " .. label, colors.white)
            put("  " .. text, stateColor)
        else
            put(" " .. label, stateColor)
        end
    end
    y = y + 1
    if y + 2 <= h then
        put(" Commands", colors.black, colors.lightGray)
        local wide = w - 2
        for i = #recentCommands, 1, -1 do
            if y >= h then break end
            local entry = recentCommands[i]
            put(" " .. entry.t, colors.gray)
            put("  " .. entry.text:sub(1, wide), colors.white)
            if #entry.text > wide then put("  " .. entry.text:sub(wide + 1, wide * 2), colors.white) end
        end
        if #recentCommands == 0 then put(" none yet", colors.gray) end
    end
    win.setVisible(true)
end

local function handleIncoming(message)
    local ok, data = pcall(textutils.unserialiseJSON, message)
    if not ok or type(data) ~= "table" or data.event ~= "message" then return end
    if data.id then
        if seenIds[data.id] then return end
        seenIds[data.id] = true
        seenCount = seenCount + 1
        if seenCount > 500 then seenIds, seenCount = { [data.id] = true }, 1 end
    end
    if type(data.tags) == "table" then
        for _, tag in ipairs(data.tags) do
            if tag == "gateway" then return end
        end
    end
    local age = os.epoch("utc") / 1000 - (tonumber(data.time) or 0)
    if age > MAX_AGE then
        addLine("ignored old message: " .. tostring(data.message))
        return
    end
    inbox[#inbox + 1] = tostring(data.message or "")
    os.queueEvent("gateway_command")
end

local function socketLoop()
    local delay = 5
    while true do
        local current = topic()
        local url = server():gsub("^http", "ws") .. "/" .. current .. "/ws" .. (resumeFrom and ("?since=" .. resumeFrom) or "")
        local opened = math.floor(os.epoch("utc") / 1000) - 5
        connection = "connecting"
        os.queueEvent("gateway_redraw")
        local ws, err = http.websocket(url, authHeaders())
        if ws then
            socket = ws
            connection = "connected"
            delay = 5
            addLine("connected to " .. server())
            while true do
                local ok, message = pcall(ws.receive, 120)
                if not ok or message == nil or current ~= topic() then break end
                handleIncoming(message)
            end
            socket = nil
            pcall(ws.close)
            if current == topic() then resumeFrom = opened end
            connection = "disconnected"
            addLine("connection closed")
        else
            connection = "no connection"
            addLine("connect failed: " .. tostring(err))
            sleep(delay)
            delay = math.min(delay * 2, 120)
        end
    end
end

local displayHandled = {}

local function displayStatus()
    return { type = "status", kind = "display", program = "gateway", id = os.getComputerID(), label = os.getComputerLabel(), version = version,
        connection = connection, sentToday = sentToday(), alerts = alertsOn() }
end

local function displayReply(id, command, ok, message, extra)
    local reply = { type = "result", id = os.getComputerID(), command = command, ok = ok, message = message }
    for k, v in pairs(extra or {}) do reply[k] = v end
    rednet.send(id, reply, protocolOf("display"))
end

local function handleDisplay(id, message)
    if type(message) ~= "table" or message.type ~= "command" or type(message.command) ~= "string" then return end
    local target = message.target
    if target ~= nil and target ~= os.getComputerID() and target ~= os.getComputerLabel() then return end
    local command = message.command
    if command == "status" and not message.seq then
        rednet.send(id, displayStatus(), protocolOf("display"))
        return
    end
    rednet.send(id, { type = "ack", id = os.getComputerID(), command = command, ok = DISPLAY_COMMANDS[command] == true }, protocolOf("display"))
    if message.seq then
        local key = id .. ":" .. tostring(message.seq)
        if displayHandled[key] then return end
        displayHandled[key] = true
    end
    if command == "status" then
        rednet.send(id, displayStatus(), protocolOf("display"))
    elseif command == "update" then
        local updated, info = selfUpdate(true)
        if updated then
            displayReply(id, command, true, "updated to v" .. tostring(info) .. ", rebooting")
            sleep(0.5)
            os.reboot()
        end
        if updated == nil then return displayReply(id, command, false, "update failed: " .. tostring(info)) end
        displayReply(id, command, true, "v" .. version .. " is up to date")
    elseif command == "diag" then
        displayReply(id, command, true, "diagnostics", { text = ownDiag() })
    elseif command == "reboot" then
        displayReply(id, command, true, "rebooting")
        sleep(0.5)
        os.reboot()
    elseif command == "name" then
        local name = tostring(message.value or "")
        if name == "" then return displayReply(id, command, false, "name expected") end
        os.setComputerLabel(name)
        displayReply(id, command, true, "renamed to " .. name)
        rednet.send(id, displayStatus(), protocolOf("display"))
    end
end

local function poll()
    for kind in pairs(BASES) do
        rednet.broadcast({ type = "command", command = "status" }, protocolOf(kind))
    end
end

local function ask(prompt)
    term.setBackgroundColor(colors.black)
    term.clear()
    term.setCursorPos(1, 1)
    term.setTextColor(colors.white)
    print(prompt)
    write("> ")
    local value = read()
    return value
end

local function mainLoop()
    poll()
    rednet.broadcast(displayStatus(), protocolOf("display"))
    publish(("gateway v%s online, send help for commands"):format(version), "Gateway online", 2)
    local updateAt
    if settings.get(PREFIX .. "updateAll") then
        settings.unset(PREFIX .. "updateAll")
        settings.save()
        updateAt = os.clock() + 10
    end
    local ticks = 0
    local lastUpdateCheck = os.clock()
    draw()
    pcall(drawMonitor)
    while true do
        local event, a, b, c = os.pullEvent()
        if event == "rednet_message" then
            local kind = kindOf(c)
            if kind == "display" then
                remember(a, b, kind)
                handleDisplay(a, b)
                onReply(a, b)
            elseif kind then
                remember(a, b, kind)
                onReply(a, b)
            end
        elseif event == "gateway_tick" then
            ticks = ticks + 1
            jobTick()
            checkBatches()
            if ticks % 5 == 0 then
                poll()
                checkAlerts()
                draw()
                pcall(drawMonitor)
            end
            if ticks % 60 == 0 then rednet.broadcast(displayStatus(), protocolOf("display")) end
            if updateAt and os.clock() > updateAt then
                updateAt = nil
                updateAll(function(body) publish(body, "Update", nil, { answer = true }) end)
            end
            if rebootWhenSent and #outbox == 0 and not sending then os.reboot() end
            if os.clock() - lastUpdateCheck > UPDATE_CHECK then
                lastUpdateCheck = os.clock()
                if selfUpdate(false) then os.reboot() end
            end
        elseif event == "gateway_command" then
            while #inbox > 0 do
                local text = table.remove(inbox, 1)
                local ok, err = pcall(runText, text)
                if not ok then
                    addLine("error: " .. tostring(err))
                    publish("error: " .. tostring(err), "Gateway error", nil, { answer = true })
                end
            end
            pcall(drawMonitor)
        elseif event == "monitor_resize" or event == "peripheral" or event == "peripheral_detach" then
            monitorName, monitorWindow = nil, nil
            pcall(drawMonitor)
        elseif event == "gateway_redraw" then
            draw()
        elseif event == "key" then
            if a == keys.q then
                term.clear()
                term.setCursorPos(1, 1)
                return
            elseif a == keys.t then
                local value = ask("New topic, empty = random, the old one stops working:")
                if value then
                    settings.set(PREFIX .. "topic", value ~= "" and value or randomTopic())
                    settings.save()
                    resumeFrom = nil
                    if socket then pcall(socket.close) end
                end
                draw()
            elseif a == keys.s then
                local value = ask("Server, empty = " .. SERVER .. ", now " .. server() .. ":")
                if value then
                    settings.set(PREFIX .. "server", value)
                    value = ask("Access token (tk_...), paste with Ctrl+V, empty = none, - = keep:")
                    if value and value ~= "-" then settings.set(PREFIX .. "token", value) end
                    value = ask("Topic, empty = keep " .. topic() .. ":")
                    if value and value ~= "" then settings.set(PREFIX .. "topic", value) end
                    settings.save()
                    resumeFrom = nil
                    if socket then pcall(socket.close) end
                end
                draw()
            elseif a == keys.a then
                settings.set(PREFIX .. "alerts", not alertsOn())
                settings.save()
                draw()
            elseif a == keys.u then
                local updated = selfUpdate(true)
                if updated then os.reboot() end
                addLine("v" .. version .. " is up to date")
            end
        end
    end
end

local function tickLoop()
    while true do
        sleep(1)
        os.queueEvent("gateway_tick")
    end
end

addLine(("start v%s"):format(version))
local ok, err = pcall(parallel.waitForAny, mainLoop, socketLoop, publishLoop, tickLoop)
if not ok then
    pcall(writeLog, "crash: " .. tostring(err))
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.red)
    term.clear()
    term.setCursorPos(1, 1)
    print("Gateway crashed: " .. tostring(err))
    print("Restarting in 10 seconds, Q to stay here.")
    local timer = os.startTimer(10)
    while true do
        local event, a = os.pullEvent()
        if event == "timer" and a == timer then os.reboot() end
        if event == "key" and a == keys.q then return end
    end
end
