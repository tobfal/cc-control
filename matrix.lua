local timeOk, timeConfig = pcall(dofile, "/config.lua")
local function localDate(format)
    if timeOk and type(timeConfig) == "table" and type(timeConfig.date) == "function" then return timeConfig.date(format) end
    return os.date("!" .. format, math.floor(os.epoch("local") / 1000))
end
local BASE_PROTOCOL = "matrix"
local PREFIX = "matrix."
local TICK_SECONDS = 1
local STATUS_SECONDS = 2
local RESCAN_SECONDS = 5
local MAX_EVENTS = 40
local SENT_EVENTS = 12
local LOG_FILE = "/matrix.log"
local LOG_LIMIT = 65536
local DATA_FILE = "/matrix_data.csv"
local DATA_LIMIT = 196608
local DATA_SECONDS = 10
local UPLOAD_DATA = 160000
local SMOOTH_READINGS = 10
local HOLD_SECONDS = 10

local DEFAULTS = {
    lowWarn = 0.1,
}

local LIMITS = {
    { key = "lowWarn", label = "Warn below", kind = "fraction" },
}

local HINTS = {
    fraction = "percent, e.g. 10",
}

local LIMIT_BY_KEY = {}
for _, entry in ipairs(LIMITS) do LIMIT_BY_KEY[entry.key] = entry end

local version = "?"
do
    local ok, config = pcall(dofile, "/config.lua")
    if ok and type(config) == "table" then version = tostring(config.version) end
end

local function get(key)
    return settings.get(PREFIX .. key, DEFAULTS[key])
end

local function set(key, value)
    settings.set(PREFIX .. key, value)
    settings.save()
end

local function selfUpdate(force)
    local ok, config = pcall(dofile, "/config.lua")
    if not ok or type(config) ~= "table" or type(config.selfUpdate) ~= "function" then return nil, "config.lua missing or outdated" end
    return config.selfUpdate("matrix", force)
end

local function protocol()
    local group = settings.get("strip.group")
    if type(group) == "string" and group ~= "" then return BASE_PROTOCOL .. ":" .. group end
    return BASE_PROTOCOL
end

local modemSide
for _, name in ipairs(peripheral.getNames()) do
    if peripheral.hasType(name, "modem") and peripheral.call(name, "isWireless") then
        modemSide = name
        break
    end
end
if modemSide then rednet.open(modemSide) end

local events = {}
local lastError

local function writeLog(text)
    if fs.exists(LOG_FILE) and fs.getSize(LOG_FILE) > LOG_LIMIT then
        if fs.exists(LOG_FILE .. ".old") then fs.delete(LOG_FILE .. ".old") end
        fs.move(LOG_FILE, LOG_FILE .. ".old")
    end
    local file = fs.open(LOG_FILE, "a")
    if not file then return end
    file.writeLine(localDate("%Y-%m-%d %H:%M:%S ") .. text)
    file.close()
end

local function addEvent(text, color)
    table.insert(events, 1, { t = localDate("%H:%M"), text = text, color = color or colors.white })
    while #events > MAX_EVENTS do table.remove(events) end
    writeLog(text)
end

local function short(value)
    if type(value) ~= "number" then return "?" end
    local abs = math.abs(value)
    if abs >= 1e12 then return ("%.2fT"):format(value / 1e12) end
    if abs >= 1e9 then return ("%.2fG"):format(value / 1e9) end
    if abs >= 1e6 then return ("%.2fM"):format(value / 1e6) end
    if abs >= 1e4 then return ("%.1fk"):format(value / 1e3) end
    if value == math.floor(value) then return ("%d"):format(value) end
    return ("%.1f"):format(value)
end

local function pct(value)
    if type(value) ~= "number" then return "?" end
    return ("%d%%"):format(math.floor(value * 100 + 0.5))
end

local function duration(seconds)
    seconds = math.max(0, math.floor(seconds))
    if seconds < 60 then return seconds .. "s" end
    if seconds < 3600 then return math.floor(seconds / 60) .. "m" end
    if seconds < 86400 * 2 then return ("%dh%02dm"):format(math.floor(seconds / 3600), math.floor(seconds % 3600 / 60)) end
    return ("%dd%02dh"):format(math.floor(seconds / 86400), math.floor(seconds % 86400 / 3600))
end

local function shown(entry, value)
    if entry.kind == "fraction" then return pct(value) end
    return tostring(value)
end

local devices = {}
local lastScan = -100

local partialSince
local lastRewrap = -100
local fieldNames = {}

local function findDevices()
    lastScan = os.clock()
    devices.matrix = peripheral.find("inductionPort")
end

local function rewrap()
    lastRewrap = os.clock()
    local device = devices.matrix
    if not device then return end
    local name = peripheral.getName(device)
    devices.matrix = peripheral.wrap(name) or device
end

local function methodList()
    local device = devices.matrix
    if not device then return "no induction port" end
    local names = peripheral.getMethods(peripheral.getName(device)) or {}
    table.sort(names)
    local missing = {}
    for _, field in ipairs(fieldNames) do
        if type(device[field]) ~= "function" then missing[#missing + 1] = field end
    end
    return { table.concat(names, " "), "missing: " .. (#missing > 0 and table.concat(missing, " ") or "none") }
end

local function invoke(device, method, ...)
    if not device then return false, "not connected" end
    local fn = device[method]
    if type(fn) ~= "function" then return false, "unknown method " .. method end
    return pcall(fn, ...)
end

local function call(device, method, ...)
    local ok, value = invoke(device, method, ...)
    if ok then return value end
    return nil
end

local function toFE(value)
    if type(value) ~= "number" then return nil end
    local helper = rawget(_G, "mekanismEnergyHelper")
    if type(helper) == "table" and type(helper.joulesToFE) == "function" then
        local ok, result = pcall(helper.joulesToFE, value)
        if ok and type(result) == "number" then return result end
    end
    return value
end

local FIELDS = {
    { "energy", "getEnergyFilledPercentage" },
    { "stored", "getEnergy", toFE },
    { "capacity", "getMaxEnergy", toFE },
    { "input", "getLastInput", toFE },
    { "output", "getLastOutput", toFE },
    { "transferCap", "getTransferCap", toFE },
    { "cells", "getInstalledCells" },
    { "providers", "getInstalledProviders" },
    { "length", "getLength" },
    { "width", "getWidth" },
    { "height", "getHeight" },
}

for _, field in ipairs(FIELDS) do fieldNames[#fieldNames + 1] = field[2] end

local data

local function sample()
    local started = os.epoch("utc")
    local m = {}
    local tasks = {}
    for i, field in ipairs(FIELDS) do
        tasks[i] = function()
            local value = call(devices.matrix, field[2])
            if field[3] then value = field[3](value) end
            m[field[1]] = value
        end
    end
    parallel.waitForAll(table.unpack(tasks))
    m.online = m.capacity ~= nil
    return { matrix = m, sampleMs = os.epoch("utc") - started }
end

local level

local function timeLeft(m)
    if type(m.net) ~= "number" or type(m.stored) ~= "number" or type(m.capacity) ~= "number" then return nil end
    if m.net > 0 and m.capacity > m.stored then return "full in " .. duration((m.capacity - m.stored) / m.net / 20) end
    if m.net < 0 then return "empty in " .. duration(m.stored / -m.net / 20) end
    return nil
end

local function stateOf()
    local m = data.matrix
    if not m.online then return "NOT FOUND", colors.gray end
    local energy = type(m.energy) == "number" and m.energy or 0
    if energy <= 0.001 then return "EMPTY", colors.red end
    if energy < get("lowWarn") then return "LOW: " .. pct(energy), colors.orange end
    if energy >= 0.999 then return "FULL", colors.lime end
    if (m.net or 0) > 0 then return "CHARGING", colors.lime end
    if (m.net or 0) < 0 then return "DISCHARGING", colors.yellow end
    return "IDLE", colors.white
end

local function detailOf()
    local m = data.matrix
    if not m.online then return "connect an induction port with a wired modem" end
    if m.partial then return ("%s of %s FE, input and output not readable, place the computer or modem on the port again"):format(short(m.stored), short(m.capacity)) end
    local left = timeLeft(m)
    return ("%s of %s FE, in %s out %s FE/t%s"):format(short(m.stored), short(m.capacity), short(m.input), short(m.output), left and (", " .. left) or "")
end

local readings = {}
local lastGood

local function smooth(m)
    if not m.online then
        readings, lastGood = {}, nil
        return
    end
    if type(m.input) == "number" and type(m.output) == "number" then
        lastGood = os.clock()
        m.inputNow, m.outputNow = m.input, m.output
        readings[#readings + 1] = { m.input, m.output }
        while #readings > SMOOTH_READINGS do table.remove(readings, 1) end
    end
    if #readings > 0 and lastGood and os.clock() - lastGood <= HOLD_SECONDS then
        local input, output = 0, 0
        for _, reading in ipairs(readings) do
            input, output = input + reading[1], output + reading[2]
        end
        m.input, m.output = input / #readings, output / #readings
        m.net = m.input - m.output
        m.partial = false
    else
        readings = {}
        m.input, m.output, m.net = nil, nil, nil
        m.partial = true
    end
end

local function tick()
    if os.clock() - lastScan > RESCAN_SECONDS and not (data and data.matrix.online) then findDevices() end
    local before = data and data.matrix.online
    data = sample()
    local m = data.matrix
    smooth(m)
    if before ~= nil and before ~= m.online then
        addEvent(m.online and "induction matrix found" or "induction matrix lost", m.online and colors.lime or colors.red)
    end
    if not m.online then return end
    if m.partial then
        if not partialSince then
            partialSince = os.clock()
            addEvent("port answers without input and output, trying to bind it again", colors.orange)
        end
        if os.clock() - lastRewrap >= 30 then rewrap() end
    elseif partialSince then
        partialSince = nil
        addEvent("input and output readable again", colors.lime)
    end
    local energy = type(m.energy) == "number" and m.energy or 0
    local now = (energy <= 0.001 and "empty") or (energy < get("lowWarn") and "low") or (energy >= 0.999 and "full") or "ok"
    if level and now ~= level then
        if now == "empty" then
            addEvent("battery empty", colors.red)
        elseif now == "low" and level ~= "empty" then
            addEvent("battery low: " .. pct(energy), colors.orange)
        elseif now == "full" then
            addEvent("battery full", colors.lime)
        elseif now == "ok" and (level == "low" or level == "empty") then
            addEvent("battery ok again: " .. pct(energy), colors.lime)
        end
    end
    level = now
end

local CSV_COLUMNS = { "energy", "stored", "capacity", "input", "output", "net" }

local function csvValue(value)
    if value == nil then return "" end
    if value == true then return "1" end
    if value == false then return "0" end
    if type(value) == "number" then
        if value == math.floor(value) then return ("%d"):format(value) end
        return ("%.4g"):format(value)
    end
    return '"' .. tostring(value):gsub('"', "'") .. '"'
end

local function writeData()
    if not data or not data.matrix.online then return end
    if fs.exists(DATA_FILE) and fs.getSize(DATA_FILE) > DATA_LIMIT then
        if fs.exists(DATA_FILE .. ".old") then fs.delete(DATA_FILE .. ".old") end
        fs.move(DATA_FILE, DATA_FILE .. ".old")
    end
    local fresh = not fs.exists(DATA_FILE)
    local file = fs.open(DATA_FILE, "a")
    if not file then return end
    if fresh then file.writeLine("time," .. table.concat(CSV_COLUMNS, ",") .. ",readMs") end
    local values = { localDate("%Y-%m-%d %H:%M:%S") }
    for _, key in ipairs(CSV_COLUMNS) do values[#values + 1] = csvValue(data.matrix[key]) end
    values[#values + 1] = csvValue(data.sampleMs)
    file.writeLine(table.concat(values, ","))
    file.close()
end

local function readFile(path, limit)
    if not fs.exists(path) then return nil end
    local file = fs.open(path, "r")
    if not file then return nil end
    local content = file.readAll() or ""
    file.close()
    if limit and #content > limit then
        content = content:sub(#content - limit + 1)
        content = content:sub((content:find("\n") or 0) + 1)
    end
    return content
end

local function settingsList()
    local list = {}
    for _, entry in ipairs(LIMITS) do
        list[#list + 1] = { key = entry.key, label = entry.label, value = shown(entry, get(entry.key)), hint = HINTS[entry.kind] }
    end
    return list
end

local function valueLines()
    if not data then return { "no data yet" } end
    local keys = {}
    for key in pairs(data.matrix) do keys[#keys + 1] = key end
    table.sort(keys)
    local parts = {}
    for _, key in ipairs(keys) do parts[#parts + 1] = key .. "=" .. csvValue(data.matrix[key]) end
    return { "matrix: " .. table.concat(parts, " "), "read time " .. tostring(data.sampleMs) .. " ms" }
end

local function controlLines()
    local state = data and select(1, stateOf()) or "?"
    return {
        ("state %s, detail %s"):format(state, tostring(data and detailOf())),
        ("device %s, modem %s"):format(tostring(devices.matrix and peripheral.getName(devices.matrix)), tostring(modemSide)),
        "last error " .. tostring(lastError),
    }
end

local function uploadLogs()
    local ok, config = pcall(dofile, "/config.lua")
    if not ok or type(config) ~= "table" or type(config.pasteText) ~= "function" then return false, "config.lua outdated" end
    local out = { "===== matrix " .. tostring(os.getComputerLabel() or os.getComputerID()) .. " v" .. version .. " =====" }
    for _, text in ipairs(controlLines()) do out[#out + 1] = text end
    for _, entry in ipairs(settingsList()) do out[#out + 1] = entry.label .. ": " .. entry.value end
    for _, text in ipairs(valueLines()) do out[#out + 1] = text end
    for _, path in ipairs({ LOG_FILE .. ".old", LOG_FILE }) do
        local content = readFile(path)
        if content then
            out[#out + 1] = "===== " .. path .. " ====="
            out[#out + 1] = content
        end
    end
    local csv = readFile(DATA_FILE, UPLOAD_DATA)
    if csv then
        out[#out + 1] = "===== " .. DATA_FILE .. " (every " .. DATA_SECONDS .. "s, newest last) ====="
        out[#out + 1] = csv
    end
    local uploaded, code = config.pasteText(table.concat(out, "\n"), "matrixlog")
    if not uploaded then return false, tostring(code) end
    addEvent("log uploaded, pastebin code " .. code, colors.lightBlue)
    return true, code
end

local function diagText()
    local ok, config = pcall(dofile, "/config.lua")
    if not ok or type(config) ~= "table" or type(config.diagText) ~= "function" then return nil end
    return config.diagText("matrix", {
        { "control", controlLines },
        { "settings", function()
            local lines = {}
            for _, entry in ipairs(settingsList()) do lines[#lines + 1] = entry.label .. ": " .. entry.value end
            return lines
        end },
        { "current values", valueLines },
        { "port methods", methodList },
        { LOG_FILE .. " (end)", config.fileTail(LOG_FILE, 8000) },
        { DATA_FILE .. " (end, every " .. DATA_SECONDS .. "s)", config.fileTail(DATA_FILE, 4000) },
    })
end

local function applySetting(key, value)
    local entry = LIMIT_BY_KEY[key]
    if not entry then return false, "unknown setting " .. tostring(key) end
    value = tonumber(value)
    if not value then return false, "number expected" end
    if value < 0 then return false, "must not be negative" end
    if value > 1 then value = value / 100 end
    if value > 1 then return false, "0 to 100 expected" end
    set(key, value)
    local text = entry.label .. " = " .. shown(entry, value)
    addEvent(text, colors.lightBlue)
    return true, text
end

local function statusMessage()
    local state, color = stateOf()
    local sent = {}
    for i = 1, math.min(SENT_EVENTS, #events) do sent[i] = events[i] end
    return {
        type = "status",
        kind = "matrix",
        id = os.getComputerID(),
        label = os.getComputerLabel(),
        version = version,
        state = state,
        stateColor = color,
        detail = detailOf(),
        matrix = data.matrix,
        lowWarn = get("lowWarn"),
        events = sent,
        sampleMs = data.sampleMs,
        time = os.epoch("utc"),
    }
end

local KNOWN = {
    status = true, set = true, config = true, name = true, update = true, reboot = true, log = true, diag = true,
}
local handled = {}

local function respond(id, command, ok, text, extra)
    local message = { type = "result", id = os.getComputerID(), command = command, ok = ok, message = text }
    for k, v in pairs(extra or {}) do message[k] = v end
    rednet.send(id, message, protocol())
end

local function handle(id, message)
    if type(message) ~= "table" or message.type ~= "command" or type(message.command) ~= "string" then return end
    local targetId = message.target
    if targetId ~= nil and targetId ~= os.getComputerID() and targetId ~= os.getComputerLabel() then return end
    local command = message.command
    if command == "status" and not message.seq then
        if data then rednet.send(id, statusMessage(), protocol()) end
        return
    end
    rednet.send(id, { type = "ack", id = os.getComputerID(), command = command, ok = KNOWN[command] == true }, protocol())
    if message.seq then
        local key = id .. ":" .. tostring(message.seq)
        if handled[key] then return end
        handled[key] = true
    end
    local who = "remote #" .. id
    if command == "status" then
        if data then rednet.send(id, statusMessage(), protocol()) end
    elseif command == "set" then
        respond(id, command, applySetting(message.key, message.value))
    elseif command == "config" then
        respond(id, command, true, "settings", { list = settingsList() })
    elseif command == "log" then
        local ok, code = uploadLogs()
        respond(id, command, ok, ok and ("log uploaded, pastebin code " .. code) or code)
    elseif command == "diag" then
        local text = diagText()
        respond(id, command, text ~= nil, text and "diagnostics" or "config.lua outdated", { text = text })
    elseif command == "name" then
        local name = tostring(message.value or "")
        if name == "" then return respond(id, command, false, "name expected") end
        os.setComputerLabel(name)
        addEvent("renamed to " .. name, colors.lightBlue)
        respond(id, command, true, "renamed to " .. name)
    elseif command == "update" then
        local updated, info = selfUpdate(true)
        if updated == nil then return respond(id, command, false, "update failed: " .. tostring(info)) end
        if not updated then return respond(id, command, true, "v" .. version .. " is up to date") end
        respond(id, command, true, "updated to v" .. tostring(info) .. ", rebooting")
        addEvent("updated by " .. who, colors.lightBlue)
        sleep(0.5)
        os.reboot()
    elseif command == "reboot" then
        respond(id, command, true, "rebooting")
        sleep(0.5)
        os.reboot()
    end
    if data then rednet.broadcast(statusMessage(), protocol()) end
end

local TERMINATED = "Terminated"

local function controlLoop()
    local lastStatus = -100
    local lastData = -100
    while true do
        local ok, err = pcall(tick)
        if not ok and err == TERMINATED then error(err, 0) end
        if not ok and err ~= lastError then
            lastError = err
            addEvent("error: " .. tostring(err), colors.red)
        end
        if os.clock() - lastData >= DATA_SECONDS then
            lastData = os.clock()
            pcall(writeData)
        end
        if modemSide and data and os.clock() - lastStatus >= STATUS_SECONDS then
            lastStatus = os.clock()
            pcall(rednet.broadcast, statusMessage(), protocol())
        end
        sleep(TICK_SECONDS)
    end
end

local updateChecked = false

local function netLoop()
    if not updateChecked then
        updateChecked = true
        if selfUpdate(false) then
            addEvent("updated, rebooting", colors.lightBlue)
            sleep(0.5)
            os.reboot()
        end
    end
    while true do
        local _, id, message, proto = os.pullEvent("rednet_message")
        if proto == protocol() then
            local ok, err = pcall(handle, id, message)
            if not ok and err == TERMINATED then error(err, 0) end
            if not ok then addEvent("command error: " .. tostring(err), colors.red) end
        end
    end
end

local function line(y, text, color, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setBackgroundColor(bg or colors.black)
    term.setTextColor(color or colors.white)
    term.clearLine()
    term.write(tostring(text):sub(1, w))
end

local function draw()
    local w, h = term.getSize()
    term.setBackgroundColor(colors.black)
    term.clear()
    local group = settings.get("strip.group")
    local title = " " .. (os.getComputerLabel() or "Induction Matrix")
    local right = ((group and group ~= "") and ("[" .. group .. "] ") or "") .. "v" .. version .. " "
    line(1, title .. string.rep(" ", math.max(1, w - #title - #right)) .. right, colors.white, colors.blue)
    if not data then
        line(3, "Starting...", colors.lightGray)
        return
    end
    local state, color = stateOf()
    line(2, state, color)
    local m = data.matrix
    local y = 3
    if not modemSide then
        line(y, "No wireless modem: remote and display", colors.orange)
        line(y + 1, "can not reach this computer.", colors.orange)
        y = y + 2
    end
    if m.online then
        line(y, ("Stored %s of %s FE (%s)"):format(short(m.stored), short(m.capacity), pct(m.energy)), colors.white)
        local barW = w - 2
        local filled = math.floor(barW * math.max(0, math.min(1, m.energy or 0)) + 0.5)
        term.setCursorPos(2, y + 1)
        term.setBackgroundColor(colors.cyan)
        term.write(string.rep(" ", filled))
        term.setBackgroundColor(colors.gray)
        term.write(string.rep(" ", barW - filled))
        line(y + 2, ("In %s  out %s  net %s FE/t"):format(short(m.input), short(m.output), short(m.net)), colors.white)
        line(y + 3, ("%s  max %s FE/t"):format(timeLeft(m) or "steady", short(m.transferCap)), colors.lightGray)
        line(y + 4, ("%sx%sx%s, %s cells, %s providers"):format(tostring(m.width), tostring(m.length), tostring(m.height), tostring(m.cells), tostring(m.providers)), colors.gray)
    else
        line(y, "No induction port found.", colors.orange)
        line(y + 1, "Connect one with a wired modem.", colors.lightGray)
    end
    local top = y + 6
    for i = 1, h - top do
        local event = events[i]
        if event then line(top + i - 1, event.t .. " " .. event.text, event.color) end
    end
    line(h, "W warn level  P log  N name  G group  U update", colors.lightGray)
end

local function ask(prompt, hint)
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    print(prompt)
    if hint then
        term.setTextColor(colors.lightGray)
        print(hint)
        term.setTextColor(colors.white)
    end
    write("> ")
    return read()
end

local function uiLoop()
    if modemSide and settings.get("strip.group") == nil then
        local group = ask("Group (like a password, empty = public)", "Use the same group on your remote and gateway.")
        settings.set("strip.group", group or "")
        settings.save()
    end
    local timer = os.startTimer(1)
    while true do
        draw()
        local event, a = os.pullEvent()
        if event == "timer" and a == timer then
            timer = os.startTimer(1)
        elseif event == "char" then
            local key = a:lower()
            if key == "w" then
                local value = ask("Warn below", HINTS.fraction)
                if value and value ~= "" then applySetting("lowWarn", value) end
            elseif key == "n" then
                local name = ask("Name")
                if name and name ~= "" then
                    os.setComputerLabel(name)
                    addEvent("renamed to " .. name, colors.lightBlue)
                end
            elseif key == "g" then
                local group = ask("Group (empty = public)", "current: " .. tostring(settings.get("strip.group") or ""))
                if group then
                    settings.set("strip.group", group)
                    settings.save()
                end
            elseif key == "p" then
                term.clear()
                term.setCursorPos(1, 1)
                print("Uploading log...")
                local ok, code = uploadLogs()
                print(ok and ("Pastebin code: " .. code) or code)
                print("Press any key")
                os.pullEvent("char")
            elseif key == "u" then
                term.clear()
                term.setCursorPos(1, 1)
                print("Updating...")
                local updated, info = selfUpdate(true)
                if updated then os.reboot() end
                print(updated == nil and ("Update failed: " .. tostring(info)) or ("v" .. version .. " is up to date"))
                sleep(2)
            end
            timer = os.startTimer(1)
        elseif event == "term_resize" then
            timer = os.startTimer(1)
        end
    end
end

findDevices()
data = sample()
addEvent("program started" .. (data.matrix.online and (", battery " .. pct(data.matrix.energy)) or ", induction matrix not found"), colors.white)

local function guarded(name, loop)
    return function()
        local last
        while true do
            local ok, err = pcall(loop)
            if not ok and err == TERMINATED then error(err, 0) end
            local text = name .. " loop " .. (ok and "ended" or ("crashed: " .. tostring(err))) .. ", restarting"
            if text ~= last then
                last = text
                pcall(addEvent, text, colors.red)
            end
            sleep(1)
        end
    end
end

local ok, err = pcall(parallel.waitForAny, guarded("control", controlLoop), guarded("network", netLoop), guarded("screen", uiLoop))
term.setBackgroundColor(colors.black)
term.setTextColor(colors.white)
term.clear()
term.setCursorPos(1, 1)
if not ok and err == TERMINATED then
    pcall(addEvent, "program terminated", colors.orange)
    print("Program stopped. Run matrix to start it again.")
    return
end
pcall(addEvent, "program crashed: " .. tostring(err), colors.red)
print("Program crashed:")
print(tostring(err))
