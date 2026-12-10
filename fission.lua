local timeOk, timeConfig = pcall(dofile, "/config.lua")
local function localDate(format)
    if timeOk and type(timeConfig) == "table" and type(timeConfig.date) == "function" then return timeConfig.date(format) end
    return os.date("!" .. format, math.floor(os.epoch("local") / 1000))
end
local BASE_PROTOCOL = "reactor"
local PREFIX = "reactor."
local TICK_SECONDS = 0.2
local STATUS_SECONDS = 0.5
local RESCAN_SECONDS = 5
local MISSING_SECONDS = 1
local MAX_EVENTS = 40
local SENT_EVENTS = 12
local FLAP_WINDOW = 600
local FLAP_COUNT = 3
local LOG_FILE = "/fission.log"
local LOG_LIMIT = 65536
local USAGE_WINDOW_MS = 5000
local DATA_FILE = "/fission_data.csv"
local DATA_LIMIT = 196608
local DATA_SECONDS = 10
local UPLOAD_DATA = 160000
local DATA_COLUMNS = {
    { "mode" }, { "active", "reactor", "active" }, { "temp", "reactor", "temp" }, { "damage", "reactor", "damage" },
    { "burn", "reactor", "burn" }, { "actual", "reactor", "actual" }, { "heating", "reactor", "heating" },
    { "fuel", "reactor", "fuel" }, { "coolant", "reactor", "coolant" }, { "hot", "reactor", "heated" }, { "waste", "reactor", "waste" },
    { "boil", "boiler", "boil" }, { "water", "boiler", "water" }, { "steam", "boiler", "steam" },
    { "boilerHot", "boiler", "heated" }, { "boilerCooled", "boiler", "cooled" },
    { "production", "turbine", "production" }, { "usage", "turbine", "usage" }, { "energy", "turbine", "energy" },
    { "flow", "turbine", "flow" }, { "turbineSteam", "turbine", "steam" }, { "readMs" }, { "trip" },
}

local DEFAULTS = {
    maxTemp = 1000,
    maxDamage = 0,
    minCoolant = 0.2,
    maxHeated = 0.8,
    minWater = 0.2,
    maxSteam = 0.9,
    maxEnergy = 0.95,
    resumeEnergy = 0.7,
    maxWaste = 0.9,
    autoRestart = true,
    restartDelay = 10,
    backup = false,
}

local LIMITS = {
    { key = "autoRestart", label = "Auto restart", kind = "bool" },
    { key = "restartDelay", label = "Restart delay", kind = "seconds" },
    { key = "maxTemp", label = "Max temperature", kind = "temp" },
    { key = "maxDamage", label = "Max damage", kind = "damage" },
    { key = "minCoolant", label = "Min reactor coolant", kind = "fraction" },
    { key = "maxHeated", label = "Max hot coolant", kind = "fraction" },
    { key = "minWater", label = "Min boiler water", kind = "fraction" },
    { key = "maxSteam", label = "Max boiler steam", kind = "fraction" },
    { key = "maxEnergy", label = "Stop at turbine energy", kind = "fraction" },
    { key = "resumeEnergy", label = "Resume at turbine energy", kind = "fraction" },
    { key = "maxWaste", label = "Max waste", kind = "fraction" },
    { key = "backup", label = "Backup for fusion", kind = "bool" },
}

local HINTS = {
    bool = "on or off",
    seconds = "seconds",
    temp = "Kelvin, damage starts at 1200",
    damage = "percent, 0 = stop at any damage",
    fraction = "percent, e.g. 90",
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
    return config.selfUpdate("fission", force)
end

local function protocol(base)
    local group = settings.get("strip.group")
    if type(group) == "string" and group ~= "" then return (base or BASE_PROTOCOL) .. ":" .. group end
    return base or BASE_PROTOCOL
end

local FUSION_PROTOCOL = "fusion"
local FUSION_TIMEOUT = 15
local fusions = {}

local function burningFusion()
    if not get("backup") then return nil end
    local names = {}
    for id, entry in pairs(fusions) do
        if os.clock() - entry.seen <= FUSION_TIMEOUT and entry.burning then names[#names + 1] = entry.label or ("#" .. id) end
    end
    if #names == 0 then return nil end
    table.sort(names)
    return table.concat(names, ", ")
end

for _, pair in ipairs({ { "/reactor.log", LOG_FILE }, { "/reactor.log.old", LOG_FILE .. ".old" }, { "/reactor_data.csv", DATA_FILE }, { "/reactor_data.csv.old", DATA_FILE .. ".old" } }) do
    if fs.exists(pair[1]) and not fs.exists(pair[2]) then fs.move(pair[1], pair[2]) end
end
if fs.exists("/reactor.lua") then fs.delete("/reactor.lua") end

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

local function stamp()
    return localDate("%H:%M")
end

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
    table.insert(events, 1, { t = stamp(), text = text, color = color or colors.white })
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

local function shown(entry, value)
    if entry.kind == "bool" then return value and "on" or "off" end
    if type(value) ~= "number" then return tostring(value) end
    if entry.kind == "fraction" then return pct(value) end
    if entry.kind == "temp" then return ("%dK"):format(value) end
    if entry.kind == "damage" then return short(value) .. "%" end
    if entry.kind == "seconds" then return short(value) .. "s" end
    return tostring(value)
end

local devices = {}
local lastScan = -100

local function findDevices()
    lastScan = os.clock()
    devices.reactor = peripheral.find("fissionReactorLogicAdapter") or peripheral.find("fissionReactorPort")
    devices.boiler = peripheral.find("boilerValve")
    devices.turbine = peripheral.find("turbineValve")
    devices.matrix = peripheral.find("inductionPort")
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
    { "reactor", "active", "getStatus" },
    { "reactor", "temp", "getTemperature" },
    { "reactor", "damage", "getDamagePercent" },
    { "reactor", "burn", "getBurnRate" },
    { "reactor", "actual", "getActualBurnRate" },
    { "reactor", "maxBurn", "getMaxBurnRate" },
    { "reactor", "heating", "getHeatingRate" },
    { "reactor", "fuel", "getFuelFilledPercentage" },
    { "reactor", "coolant", "getCoolantFilledPercentage" },
    { "reactor", "heated", "getHeatedCoolantFilledPercentage" },
    { "reactor", "waste", "getWasteFilledPercentage" },
    { "reactor", "forceDisabled", "isForceDisabled" },
    { "boiler", "boil", "getBoilRate" },
    { "boiler", "maxBoil", "getMaxBoilRate" },
    { "boiler", "temp", "getTemperature" },
    { "boiler", "water", "getWaterFilledPercentage" },
    { "boiler", "steam", "getSteamFilledPercentage" },
    { "boiler", "heated", "getHeatedCoolantFilledPercentage" },
    { "boiler", "cooled", "getCooledCoolantFilledPercentage" },
    { "turbine", "production", "getProductionRate", toFE },
    { "turbine", "maxProduction", "getMaxProduction", toFE },
    { "turbine", "flow", "getFlowRate" },
    { "turbine", "maxFlow", "getMaxFlowRate" },
    { "turbine", "energy", "getEnergyFilledPercentage" },
    { "turbine", "stored", "getEnergy", toFE },
    { "turbine", "capacity", "getMaxEnergy", toFE },
    { "turbine", "steam", "getSteamFilledPercentage" },
    { "matrix", "energy", "getEnergyFilledPercentage" },
    { "matrix", "stored", "getEnergy", toFE },
    { "matrix", "capacity", "getMaxEnergy", toFE },
    { "matrix", "input", "getLastInput", toFE },
    { "matrix", "output", "getLastOutput", toFE },
    { "matrix", "transferCap", "getTransferCap", toFE },
    { "matrix", "cells", "getInstalledCells" },
    { "matrix", "providers", "getInstalledProviders" },
}

local function sample()
    local started = os.epoch("utc")
    local result = { reactor = {}, boiler = {}, turbine = {}, matrix = {} }
    local tasks = {}
    for i, field in ipairs(FIELDS) do
        local group, key, method, convert = field[1], field[2], field[3], field[4]
        tasks[i] = function()
            local value = call(devices[group], method)
            if convert then value = convert(value) end
            result[group][key] = value
        end
    end
    parallel.waitForAll(table.unpack(tasks))
    local r, b, t = result.reactor, result.boiler, result.turbine
    r.online = r.active ~= nil
    r.active = r.active == true
    b.online = b.boil ~= nil
    t.online = t.production ~= nil
    result.matrix.online = result.matrix.capacity ~= nil
    result.sampleMs = os.epoch("utc") - started
    return result
end

local energyHistory = {}

local function trackUsage(d)
    local t = d.turbine
    if not t.online or type(t.stored) ~= "number" then
        energyHistory = {}
        return
    end
    local now = os.epoch("utc")
    energyHistory[#energyHistory + 1] = { t = now, stored = t.stored, production = t.production or 0 }
    while #energyHistory > 2 and now - energyHistory[2].t >= USAGE_WINDOW_MS do table.remove(energyHistory, 1) end
    local first = energyHistory[1]
    local ticks = (now - first.t) / 50
    if ticks < 20 then return end
    local produced = 0
    for i = 2, #energyHistory do
        produced = produced + energyHistory[i].production * (energyHistory[i].t - energyHistory[i - 1].t) / 50
    end
    t.usage = math.max(0, (produced - (t.stored - first.stored)) / ticks)
end

local function above(value, limit)
    return type(value) == "number" and value > limit
end

local function below(value, limit)
    return type(value) == "number" and value < limit
end

local seen = {}
local missingSince = {}

local function missing(group)
    return missingSince[group] ~= nil and os.clock() - missingSince[group] >= MISSING_SECONDS
end

local RULES = {
    {
        key = "reactor", latch = function() return seen.reactor == true end,
        trip = function() return missing("reactor") end,
        ok = function(d) return d.reactor.online end,
        text = function() return "reactor not found or not formed" end,
    },
    {
        key = "damage", latch = true,
        trip = function(d) return above(d.reactor.damage, get("maxDamage")) end,
        ok = function(d) return not above(d.reactor.damage, get("maxDamage") * 0.5) end,
        text = function(d) return "damage " .. short(d.reactor.damage) .. "%" end,
        wait = function(d) return ("damage %s%%, ok at %s%%"):format(short(d.reactor.damage), short(get("maxDamage") * 0.5)) end,
    },
    {
        key = "temp",
        trip = function(d) return above(d.reactor.temp, get("maxTemp")) end,
        ok = function(d) return not above(d.reactor.temp, get("maxTemp") - 200) end,
        text = function(d) return ("temperature %dK"):format(d.reactor.temp or 0) end,
        wait = function(d) return ("temperature %dK, resumes below %dK"):format(d.reactor.temp or 0, get("maxTemp") - 200) end,
    },
    {
        key = "coolant",
        trip = function(d) return below(d.reactor.coolant, get("minCoolant")) end,
        ok = function(d) return not below(d.reactor.coolant, math.min(0.99, get("minCoolant") + 0.2)) end,
        text = function(d) return "reactor coolant " .. pct(d.reactor.coolant) end,
        wait = function(d) return "reactor coolant " .. pct(d.reactor.coolant) .. ", resumes at " .. pct(math.min(0.99, get("minCoolant") + 0.2)) end,
    },
    {
        key = "heated",
        trip = function(d) return above(d.reactor.heated, get("maxHeated")) end,
        ok = function(d) return not above(d.reactor.heated, math.max(0, get("maxHeated") - 0.3)) end,
        text = function(d) return "hot coolant backing up " .. pct(d.reactor.heated) end,
        wait = function(d) return "hot coolant " .. pct(d.reactor.heated) .. ", resumes at " .. pct(math.max(0, get("maxHeated") - 0.3)) end,
    },
    {
        key = "boiler", device = "boiler",
        trip = function() return missing("boiler") end,
        ok = function(d) return d.boiler.online end,
        text = function() return "boiler not found" end,
    },
    {
        key = "water", device = "boiler",
        trip = function(d) return below(d.boiler.water, get("minWater")) end,
        ok = function(d) return not below(d.boiler.water, math.min(0.99, get("minWater") + 0.2)) end,
        text = function(d) return "boiler water " .. pct(d.boiler.water) end,
        wait = function(d) return "boiler water " .. pct(d.boiler.water) .. ", resumes at " .. pct(math.min(0.99, get("minWater") + 0.2)) end,
    },
    {
        key = "steam", device = "boiler", load = true,
        trip = function(d) return above(d.boiler.steam, get("maxSteam")) end,
        ok = function(d) return not above(d.boiler.steam, math.max(0, get("maxSteam") - 0.3)) end,
        text = function(d) return "boiler steam full " .. pct(d.boiler.steam) end,
        wait = function(d) return "boiler steam " .. pct(d.boiler.steam) .. ", resumes at " .. pct(math.max(0, get("maxSteam") - 0.3)) end,
    },
    {
        key = "turbine", device = "turbine",
        trip = function() return missing("turbine") end,
        ok = function(d) return d.turbine.online end,
        text = function() return "turbine not found" end,
    },
    {
        key = "energy", device = "turbine", load = true,
        trip = function(d) return type(d.turbine.energy) == "number" and d.turbine.energy >= get("maxEnergy") end,
        ok = function(d) return not above(d.turbine.energy, get("resumeEnergy")) end,
        text = function(d) return "turbine energy full " .. pct(d.turbine.energy) end,
        wait = function(d) return "turbine energy " .. pct(d.turbine.energy) .. ", resumes at " .. pct(get("resumeEnergy")) end,
    },
    {
        key = "waste", load = true,
        trip = function(d) return type(d.reactor.waste) == "number" and d.reactor.waste >= get("maxWaste") end,
        ok = function(d) return not above(d.reactor.waste, math.max(0, get("maxWaste") - 0.3)) end,
        text = function(d) return "waste tank " .. pct(d.reactor.waste) end,
        wait = function(d) return "waste tank " .. pct(d.reactor.waste) .. ", resumes at " .. pct(math.max(0, get("maxWaste") - 0.3)) end,
    },
    {
        key = "fusion", load = true,
        trip = function() return settings.get(PREFIX .. "mode") == "auto" and burningFusion() ~= nil end,
        ok = function() return burningFusion() == nil end,
        text = function() return "fusion " .. tostring(burningFusion() or "reactor") .. " is burning" end,
    },
}

local mode = settings.get(PREFIX .. "mode", "off")
local trip
local tripTimes = {}
local data
local lastActive
local expected

local function setMode(value)
    mode = value
    set("mode", value)
end

local function applies(rule)
    return not rule.device or seen[rule.device] == true
end

local function firstTrip()
    for _, rule in ipairs(RULES) do
        if applies(rule) and rule.trip(data) then return rule end
    end
    return nil
end

local function allOk()
    for _, rule in ipairs(RULES) do
        if applies(rule) and not rule.ok(data) then return false, rule end
    end
    return true
end

local function latches(rule)
    if type(rule.latch) == "function" then return rule.latch() end
    return rule.latch == true
end

local function flapping(rule)
    if rule.load or rule.latch then return false end
    local now = os.clock()
    tripTimes[#tripTimes + 1] = now
    for i = #tripTimes, 1, -1 do
        if now - tripTimes[i] > FLAP_WINDOW then table.remove(tripTimes, i) end
    end
    return #tripTimes >= FLAP_COUNT
end

local function scram()
    expected = { value = false, at = os.clock() }
    invoke(devices.reactor, "scram")
end

local function startReactor()
    if data.reactor.active then return true end
    expected = { value = true, at = os.clock() }
    local ok, err = invoke(devices.reactor, "activate")
    if not ok then
        expected = nil
        return false, err
    end
    data.reactor.active = true
    return true
end

local function restartIn()
    if not trip or trip.latched or not trip.clearSince or mode ~= "auto" or not get("autoRestart") then return nil end
    return math.max(0, math.ceil(get("restartDelay") - (os.clock() - trip.clearSince)))
end

local function stateOf()
    if not data.reactor.online then return "NOT FOUND", colors.gray end
    if data.reactor.active then return "RUNNING", colors.lime end
    if trip and trip.key == "idle" and mode == "auto" and trip.waiting then return "WAITING: " .. trip.waiting, colors.orange end
    if trip and trip.key == "fusion" and not trip.latched and mode == "auto" and not trip.resolved then return "STANDBY: " .. trip.text, colors.yellow end
    if trip and trip.key ~= "idle" then
        local text = "SCRAM: " .. trip.text
        if trip.latched then return text .. " (start manually)", colors.red end
        if trip.resolved and mode == "auto" then
            if trip.waiting then return "WAITING: " .. trip.waiting, colors.orange end
            return "WAITING TO START", colors.orange
        end
        return text, trip.color or colors.red
    end
    if mode == "auto" then return "WAITING TO START", colors.orange end
    return "STOPPED", colors.lightGray
end

local function detailOf()
    if not trip or data.reactor.active then return nil end
    if trip.latched then return "manual start needed" end
    if mode ~= "auto" then return nil end
    if trip.key == "fusion" and not trip.resolved then return "backup for fusion, starts when no fusion reactor burns" end
    if trip.key == "idle" and trip.waiting then return get("autoRestart") and "starts on its own when ok" or "auto restart is off" end
    if trip.resolved and trip.waiting then return "after SCRAM: " .. trip.text end
    if trip.waiting then return "waiting for: " .. trip.waiting end
    if not get("autoRestart") then return "auto restart is off" end
    local seconds = restartIn()
    if seconds then return ("restart in %ds"):format(seconds) end
    return nil
end

local function tick()
    if os.clock() - lastScan > RESCAN_SECONDS and not (data and data.reactor.online and data.boiler.online and data.turbine.online and data.matrix.online) then
        findDevices()
    end
    data = sample()
    trackUsage(data)
    for _, group in ipairs({ "reactor", "boiler", "turbine" }) do
        if data[group].online then
            missingSince[group] = nil
        else
            missingSince[group] = missingSince[group] or os.clock()
        end
    end
    if data.reactor.online then seen.reactor = true end
    if data.boiler.online then seen.boiler = true end
    if data.turbine.online then seen.turbine = true end
    local active = data.reactor.active

    if expected and os.clock() - expected.at > 5 then expected = nil end
    if data.reactor.online and lastActive ~= nil and active ~= lastActive then
        if expected and expected.value == active then
            expected = nil
        elseif active then
            setMode("auto")
            trip = nil
            addEvent("started outside the program", colors.lime)
        elseif mode == "auto" and not trip then
            setMode("off")
            addEvent("stopped outside the program", colors.orange)
        end
    end
    if data.reactor.online then lastActive = active end

    local rule = firstTrip()
    if rule then
        if active then
            scram()
            data.reactor.active = false
        end
        local text = rule.text(data)
        if not trip or trip.key ~= rule.key then
            local latched = (trip and trip.latched) or latches(rule) or flapping(rule)
            local color = rule.load and colors.yellow or colors.red
            local wasRunning = active or mode == "auto"
            trip = { key = rule.key, latched = latched, color = color }
            if rule.key == "fusion" then
                addEvent("standby: " .. text, colors.yellow)
            elseif wasRunning then
                addEvent((active and "SCRAM: " or "blocked: ") .. text .. (latched and ", manual start needed" or ""), color)
            end
        end
        trip.text = text
        trip.clearSince = nil
        trip.waiting = nil
        trip.resolved = nil
    elseif trip and active then
        trip = nil
    elseif trip then
        local ok, blocking = allOk()
        if mode ~= "auto" then
            if ok then trip = nil end
        elseif ok then
            trip.waiting = nil
            trip.resolved = true
            trip.clearSince = trip.clearSince or os.clock()
            if not trip.latched and get("autoRestart") and os.clock() - trip.clearSince >= get("restartDelay") then
                local started, err = startReactor()
                if started then
                    addEvent((trip.key == "idle" and "started") or (trip.key == "fusion" and "started, no fusion reactor burns") or ("restarted after: " .. trip.text), colors.lime)
                    trip = nil
                else
                    trip.text = "start failed: " .. tostring(err)
                    trip.clearSince = os.clock()
                end
            end
        else
            trip.clearSince = nil
            trip.waiting = (blocking.wait or blocking.text)(data)
            trip.resolved = blocking.key ~= trip.key
        end
    elseif mode == "auto" and not active and data.reactor.online then
        trip = { key = "idle", text = "waiting to start", clearSince = os.clock(), color = colors.orange }
    end
end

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
    if not data then return end
    if fs.exists(DATA_FILE) and fs.getSize(DATA_FILE) > DATA_LIMIT then
        if fs.exists(DATA_FILE .. ".old") then fs.delete(DATA_FILE .. ".old") end
        fs.move(DATA_FILE, DATA_FILE .. ".old")
    end
    local fresh = not fs.exists(DATA_FILE)
    local file = fs.open(DATA_FILE, "a")
    if not file then return end
    if fresh then
        local names = { "time" }
        for _, column in ipairs(DATA_COLUMNS) do names[#names + 1] = column[1] end
        file.writeLine(table.concat(names, ","))
    end
    local values = { localDate("%Y-%m-%d %H:%M:%S") }
    for _, column in ipairs(DATA_COLUMNS) do
        local value
        if column[1] == "mode" then
            value = mode
        elseif column[1] == "readMs" then
            value = data.sampleMs
        elseif column[1] == "trip" then
            value = trip and trip.text or nil
        else
            value = data[column[2]][column[3]]
        end
        values[#values + 1] = csvValue(value)
    end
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

local settingsList

local function uploadLogs()
    if not http then return false, "http is disabled" end
    local out = fs.open("/upload.log", "w")
    if not out then return false, "cannot write /upload.log" end
    out.writeLine("===== fission " .. tostring(os.getComputerLabel() or os.getComputerID()) .. " v" .. version .. " =====")
    out.writeLine("mode " .. mode .. ", state " .. (data and select(1, stateOf()) or "?"))
    for _, entry in ipairs(settingsList()) do out.writeLine(entry.label .. ": " .. entry.value) end
    if data then
        out.writeLine("===== current values =====")
        for _, group in ipairs({ "reactor", "boiler", "turbine" }) do
            local keys = {}
            for key in pairs(data[group]) do keys[#keys + 1] = key end
            table.sort(keys)
            local parts = {}
            for _, key in ipairs(keys) do parts[#parts + 1] = key .. "=" .. csvValue(data[group][key]) end
            out.writeLine(group .. ": " .. table.concat(parts, " "))
        end
    end
    for _, path in ipairs({ LOG_FILE .. ".old", LOG_FILE }) do
        local content = readFile(path)
        if content then
            out.writeLine("===== " .. path .. " =====")
            out.write(content)
        end
    end
    local csv = readFile(DATA_FILE, UPLOAD_DATA)
    if csv then
        out.writeLine("===== " .. DATA_FILE .. " (every " .. DATA_SECONDS .. "s, newest last) =====")
        local header = readFile(DATA_FILE)
        header = header and header:match("^[^\n]+")
        if header and csv:sub(1, #header) ~= header then out.writeLine(header) end
        out.write(csv)
    end
    out.close()
    local printed = {}
    local function capture(...)
        local values = table.pack(...)
        for i = 1, values.n do printed[#printed + 1] = tostring(values[i]) end
    end
    local env = {
        print = capture, write = capture, printError = capture,
        shell = { resolve = function(path) return path end, getRunningProgram = function() return "pastebin" end },
    }
    os.run(env, "/rom/programs/http/pastebin.lua", "put", "/upload.log")
    fs.delete("/upload.log")
    local text = table.concat(printed, " ")
    local code = text:match("pastebin%.com/(%w+)")
    if not code then return false, "upload failed: " .. text end
    addEvent("log uploaded, pastebin code " .. code, colors.lightBlue)
    return true, code
end

function settingsList()
    local list = {}
    for _, entry in ipairs(LIMITS) do
        list[#list + 1] = { key = entry.key, label = entry.label, value = shown(entry, get(entry.key)), hint = HINTS[entry.kind] }
    end
    return list
end

local function diagText()
    local ok, config = pcall(dofile, "/config.lua")
    if not ok or type(config) ~= "table" or type(config.diagText) ~= "function" then return nil end
    return config.diagText("fission", {
        { "control", function()
            local state = data and select(1, stateOf()) or "?"
            return {
                ("mode %s, state %s, detail %s"):format(mode, state, tostring(data and detailOf())),
                "trip " .. config.serialize(trip),
                "trips in window " .. #tripTimes .. ", seen " .. config.serialize(seen) .. ", missing since " .. config.serialize(missingSince),
                ("devices reactor=%s boiler=%s turbine=%s matrix=%s, modem %s"):format(tostring(devices.reactor ~= nil), tostring(devices.boiler ~= nil), tostring(devices.turbine ~= nil), tostring(devices.matrix ~= nil), tostring(modemSide)),
                "last error " .. tostring(lastError),
            }
        end },
        { "settings", function()
            local lines = {}
            for _, entry in ipairs(settingsList()) do lines[#lines + 1] = entry.label .. ": " .. entry.value end
            return lines
        end },
        { "current values", function()
            if not data then return "no data yet" end
            local lines = {}
            for _, group in ipairs({ "reactor", "boiler", "turbine", "matrix" }) do
                local keys = {}
                for key in pairs(data[group]) do keys[#keys + 1] = key end
                table.sort(keys)
                local parts = {}
                for _, key in ipairs(keys) do parts[#parts + 1] = key .. "=" .. csvValue(data[group][key]) end
                lines[#lines + 1] = group .. ": " .. table.concat(parts, " ")
            end
            lines[#lines + 1] = "read time " .. tostring(data.sampleMs) .. " ms"
            return lines
        end },
        { LOG_FILE .. " (end)", config.fileTail(LOG_FILE, 8000) },
        { DATA_FILE .. " (end, every " .. DATA_SECONDS .. "s)", function()
            local header = readFile(DATA_FILE)
            header = header and header:match("^[^\n]+") or ""
            local tail = config.fileTail(DATA_FILE, 6000) or ""
            if header ~= "" and tail:sub(1, #header) == header then return tail end
            return header .. "\n" .. tail
        end },
    })
end

local function applySetting(key, value)
    local entry = LIMIT_BY_KEY[key]
    if not entry then return false, "unknown setting " .. tostring(key) end
    if entry.kind == "bool" then
        if value == true or value == "on" or value == "true" or value == 1 then
            value = true
        elseif value == false or value == "off" or value == "false" or value == 0 then
            value = false
        else
            return false, "on or off expected"
        end
    else
        value = tonumber(value)
        if not value then return false, "number expected" end
        if value < 0 then return false, "must not be negative" end
        if entry.kind == "fraction" then
            if value > 1 then value = value / 100 end
            if value > 1 then return false, "0 to 100 expected" end
        end
    end
    set(key, value)
    local text = entry.label .. " = " .. shown(entry, value)
    addEvent(text, colors.lightBlue)
    return true, text
end

local function commandStart(who)
    setMode("auto")
    data = sample()
    tripTimes = {}
    local rule = firstTrip()
    if rule then
        trip = { key = rule.key, text = rule.text(data), latched = false, color = colors.orange }
        if get("autoRestart") then return false, "blocked by " .. trip.text .. ", starts when ok" end
        return false, "blocked by " .. trip.text
    end
    local ok, err = startReactor()
    if not ok then return false, "start failed: " .. tostring(err) end
    trip = nil
    addEvent("started by " .. who, colors.lime)
    return true, "reactor started"
end

local function commandStop(who)
    setMode("off")
    trip = nil
    scram()
    data.reactor.active = false
    addEvent("stopped by " .. who, colors.orange)
    return true, "reactor stopped"
end

local function commandBurn(value, who)
    value = tonumber(value)
    if not value or value < 0 then return false, "number expected" end
    local maxBurn = data.reactor.maxBurn
    if type(maxBurn) == "number" and value > maxBurn then value = maxBurn end
    local ok, err = invoke(devices.reactor, "setBurnRate", value)
    if not ok then return false, "failed: " .. tostring(err) end
    data.reactor.burn = value
    addEvent(("burn rate %s mB/t by %s"):format(short(value), who), colors.lightBlue)
    return true, ("burn rate %s mB/t"):format(short(value))
end

local function statusMessage()
    local state, color = stateOf()
    local sent = {}
    for i = 1, math.min(SENT_EVENTS, #events) do sent[i] = events[i] end
    return {
        type = "status",
        kind = "reactor",
        id = os.getComputerID(),
        label = os.getComputerLabel(),
        version = version,
        mode = mode,
        state = state,
        stateColor = color,
        detail = detailOf(),
        autoRestart = get("autoRestart"),
        backup = get("backup"),
        reactor = data.reactor,
        boiler = data.boiler,
        turbine = data.turbine,
        matrix = data.matrix.online and data.matrix or nil,
        events = sent,
        sampleMs = data.sampleMs,
        time = os.epoch("utc"),
    }
end

local KNOWN = {
    status = true, start = true, stop = true, scram = true, burn = true, set = true,
    config = true, name = true, update = true, reboot = true, log = true, diag = true,
}
local handled = {}

local function respond(id, command, ok, text, extra)
    local message = { type = "result", id = os.getComputerID(), command = command, ok = ok, message = text }
    for k, v in pairs(extra or {}) do message[k] = v end
    rednet.send(id, message, protocol())
end

local function handle(id, message)
    if type(message) ~= "table" or message.type ~= "command" or type(message.command) ~= "string" then return end
    local target = message.target
    if target ~= nil and target ~= os.getComputerID() and target ~= os.getComputerLabel() then return end
    local command = message.command
    if command == "status" and not message.seq then
        rednet.send(id, statusMessage(), protocol())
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
        rednet.send(id, statusMessage(), protocol())
    elseif command == "start" then
        respond(id, command, commandStart(who))
    elseif command == "stop" or command == "scram" then
        respond(id, command, commandStop(who))
    elseif command == "burn" then
        respond(id, command, commandBurn(message.value, who))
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
    rednet.broadcast(statusMessage(), protocol())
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
        if proto == protocol(FUSION_PROTOCOL) and type(message) == "table" and message.type == "status" and message.kind == "fusion" then
            fusions[id] = { seen = os.clock(), label = message.label, burning = type(message.fusion) == "table" and message.fusion.ignited == true }
        elseif proto == protocol() then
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
    local title = " " .. (os.getComputerLabel() or "Fission")
    local right = ((group and group ~= "") and ("[" .. group .. "] ") or "") .. "v" .. version .. " "
    line(1, title .. string.rep(" ", math.max(1, w - #title - #right)) .. right, colors.white, colors.blue)
    if not data then
        line(3, "Starting...", colors.lightGray)
        return
    end
    local state, color = stateOf()
    line(2, state, color)
    local detail = detailOf()
    if detail then line(3, detail, colors.lightGray) end
    local r, b, t = data.reactor, data.boiler, data.turbine
    local y = 4
    if not modemSide then
        line(y, "No wireless modem: remote and display", colors.orange)
        line(y + 1, "can not reach this computer.", colors.orange)
        y = y + 2
    end
    line(y, ("Reactor %sK  damage %s%%  burn %s/%s (set %s)"):format(short(r.temp), short(r.damage), short(r.actual), short(r.maxBurn), short(r.burn)), colors.white)
    line(y + 1, ("  fuel %s  coolant %s  hot %s  waste %s"):format(pct(r.fuel), pct(r.coolant), pct(r.heated), pct(r.waste)), colors.lightGray)
    if b.online then
        line(y + 2, ("Boiler  %s mB/t  water %s  steam %s"):format(short(b.boil), pct(b.water), pct(b.steam)), colors.white)
    else
        line(y + 2, "Boiler  not found", colors.gray)
    end
    if t.online then
        line(y + 3, ("Turbine %s FE/t  used %s FE/t  energy %s"):format(short(t.production), short(t.usage), pct(t.energy)), colors.white)
    else
        line(y + 3, "Turbine not found", colors.gray)
    end
    line(y + 4, ("Auto restart %s  max %dK  stop at %s  read %dms"):format(get("autoRestart") and "on" or "off", get("maxTemp"), pct(get("maxEnergy")), data.sampleMs or 0), colors.gray)
    local top = y + 6
    for i = 1, h - top do
        local event = events[i]
        if event then line(top + i - 1, event.t .. " " .. event.text, event.color) end
    end
    line(h, "S start X stop B burn A auto L limits P log N G U", colors.lightGray)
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

local function editLimits()
    term.setBackgroundColor(colors.black)
    term.clear()
    term.setCursorPos(1, 1)
    for i, entry in ipairs(settingsList()) do
        term.setTextColor(colors.white)
        write(("%2d %s"):format(i, entry.label))
        term.setTextColor(colors.lightGray)
        print(" " .. entry.value)
    end
    term.setTextColor(colors.white)
    write("Number (Enter = back): ")
    local index = tonumber(read())
    local entry = index and LIMITS[index]
    if not entry then return end
    local value = ask(entry.label, HINTS[entry.kind])
    if value and value ~= "" then applySetting(entry.key, value) end
end

local function uiLoop()
    if modemSide and settings.get("strip.group") == nil then
        local group = ask("Group (like a password, empty = public)", "Use the same group on your remote and display.")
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
            if key == "s" then
                commandStart("terminal")
            elseif key == "x" then
                commandStop("terminal")
            elseif key == "b" then
                local value = ask("Burn rate in mB/t", ("max %s"):format(short(data and data.reactor.maxBurn)))
                if value and value ~= "" then commandBurn(value, "terminal") end
            elseif key == "a" then
                applySetting("autoRestart", not get("autoRestart"))
            elseif key == "l" then
                editLimits()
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
if data.boiler.online then seen.boiler = true end
if data.turbine.online then seen.turbine = true end
if data.reactor.online then
    lastActive = data.reactor.active
    if data.reactor.active then setMode("auto") end
end
addEvent("program started, mode " .. mode, colors.white)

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
scram()
term.setBackgroundColor(colors.black)
term.setTextColor(colors.white)
term.clear()
term.setCursorPos(1, 1)
if not ok and err == TERMINATED then
    pcall(addEvent, "program terminated, reactor SCRAMed", colors.orange)
    print("Program stopped, reactor SCRAMed.")
    print("Run fission to start it again.")
    return
end
pcall(addEvent, "program crashed, reactor SCRAMed: " .. tostring(err), colors.red)
print("Program crashed, reactor SCRAMed:")
print(tostring(err))
print("Rebooting in 5 seconds...")
sleep(5)
os.reboot()
