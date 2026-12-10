local timeOk, timeConfig = pcall(dofile, "/config.lua")
local function localDate(format)
    if timeOk and type(timeConfig) == "table" and type(timeConfig.date) == "function" then return timeConfig.date(format) end
    return os.date("!" .. format, math.floor(os.epoch("local") / 1000))
end
local BASE_PROTOCOL = "fusion"
local PREFIX = "fusion."
local TICK_SECONDS = 0.5
local STATUS_SECONDS = 1
local RESCAN_SECONDS = 5
local MAX_EVENTS = 40
local SENT_EVENTS = 12
local LOG_FILE = "/fusion.log"
local LOG_LIMIT = 65536
local DATA_FILE = "/fusion_data.csv"
local DATA_LIMIT = 196608
local DATA_SECONDS = 10
local UPLOAD_DATA = 160000
local MAX_INJECTION = 98
local EXTERNAL_GRACE = 3
local FIRE_SECONDS = 10
local HOHLRAUM_FUEL = 10
local SIDES = { top = true, bottom = true, left = true, right = true, front = true, back = true }

local DEFAULTS = {
    minFuel = 0.1,
    saveFuel = false,
    maxEnergy = 0.95,
    resumeEnergy = 0.5,
}

local LIMITS = {
    { key = "minFuel", label = "Warn at fuel", kind = "fraction" },
    { key = "saveFuel", label = "Save fuel when full", kind = "bool" },
    { key = "maxEnergy", label = "Save fuel at energy", kind = "fraction" },
    { key = "resumeEnergy", label = "Full rate again at", kind = "fraction" },
}

local HINTS = {
    bool = "on or off",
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
    return config.selfUpdate("fusion", force)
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

local function kelvin(value)
    if type(value) ~= "number" then return "?K" end
    return short(value) .. "K"
end

local function shown(entry, value)
    if entry.kind == "bool" then return value and "on" or "off" end
    if type(value) ~= "number" then return tostring(value) end
    if entry.kind == "fraction" then return pct(value) end
    return tostring(value)
end

local devices = {}
local lastScan = -100

local function findDevices()
    lastScan = os.clock()
    devices.fusion = peripheral.find("fusionReactorLogicAdapter") or peripheral.find("fusionReactorPort")
    devices.turbine = peripheral.find("turbineValve")
    devices.laser = peripheral.find("laserAmplifier")
    devices.relay = peripheral.find("redstone_relay")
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

local function itemName(value)
    if type(value) ~= "table" then return nil end
    local name = value.displayName or value.name
    if type(name) ~= "string" or name == "" or name == "minecraft:air" or (tonumber(value.count) or 1) <= 0 then return nil end
    return name
end

local function hohlraumInfo(value)
    local name = itemName(value)
    if not name then return nil end
    local components = value.components
    if type(components) == "table" then components = textutils.serialize(components) end
    local fuel = tonumber(tostring(components or ""):match("fusion_fuel.-amount[:=]%s*(%d+)") or tostring(components or ""):match("amount[:=]%s*(%d+)"))
    return { name = name, fuel = fuel or 0 }
end

local FIELDS = {
    { "fusion", "ignited", "isIgnited" },
    { "fusion", "plasma", "getPlasmaTemperature" },
    { "fusion", "case", "getCaseTemperature" },
    { "fusion", "injection", "getInjectionRate" },
    { "fusion", "production", "getProductionRate", toFE },
    { "fusion", "deuterium", "getDeuteriumFilledPercentage" },
    { "fusion", "tritium", "getTritiumFilledPercentage" },
    { "fusion", "dtFuel", "getDTFuelFilledPercentage" },
    { "fusion", "water", "getWaterFilledPercentage" },
    { "fusion", "steam", "getSteamFilledPercentage" },
    { "fusion", "energy", "getEnergyFilledPercentage" },
    { "fusion", "stored", "getEnergy", toFE },
    { "fusion", "capacity", "getMaxEnergy", toFE },
    { "fusion", "envLoss", "getEnvironmentalLoss" },
    { "fusion", "transferLoss", "getTransferLoss" },
    { "fusion", "hohlraum", "getHohlraum", hohlraumInfo },
    { "fusion", "logic", "getLogicMode" },
    { "fusion", "ignition", "getIgnitionTemperature", nil, "cooled" },
    { "fusion", "maxPlasma", "getMaxPlasmaTemperature", nil, "cooled" },
    { "fusion", "maxCase", "getMaxCasingTemperature", nil, "cooled" },
    { "fusion", "minInjection", "getMinInjectionRate", nil, "cooled" },
    { "fusion", "passive", "getPassiveGeneration", toFE, "cooled" },
    { "turbine", "production", "getProductionRate", toFE },
    { "turbine", "maxProduction", "getMaxProduction", toFE },
    { "turbine", "energy", "getEnergyFilledPercentage" },
    { "turbine", "stored", "getEnergy", toFE },
    { "turbine", "flow", "getFlowRate" },
    { "turbine", "steam", "getSteamFilledPercentage" },
    { "laser", "energy", "getEnergy", toFE },
    { "laser", "maxEnergy", "getMaxEnergy", toFE },
    { "laser", "filled", "getEnergyFilledPercentage" },
    { "laser", "minThreshold", "getMinThreshold", toFE },
    { "laser", "redstone", "getRedstoneMode" },
    { "matrix", "energy", "getEnergyFilledPercentage" },
    { "matrix", "stored", "getEnergy", toFE },
    { "matrix", "capacity", "getMaxEnergy", toFE },
    { "matrix", "input", "getLastInput", toFE },
    { "matrix", "output", "getLastOutput", toFE },
    { "matrix", "transferCap", "getTransferCap", toFE },
    { "matrix", "cells", "getInstalledCells" },
    { "matrix", "providers", "getInstalledProviders" },
}

local data
local cooled = false

local function sample()
    local started = os.epoch("utc")
    local result = { fusion = {}, turbine = {}, laser = {}, matrix = {} }
    local tasks = {}
    for i, field in ipairs(FIELDS) do
        local group, key, method, convert, arg = field[1], field[2], field[3], field[4], field[5]
        tasks[i] = function()
            local value
            if arg == "cooled" then
                value = call(devices[group], method, cooled)
            else
                value = call(devices[group], method)
            end
            if convert then value = convert(value) end
            result[group][key] = value
        end
    end
    parallel.waitForAll(table.unpack(tasks))
    local f, t = result.fusion, result.turbine
    if type(f.hohlraum) == "table" then
        f.hohlraumFuel = f.hohlraum.fuel
        f.hohlraumFull = f.hohlraum.fuel >= HOHLRAUM_FUEL
        f.hohlraum = f.hohlraum.name
    end
    f.online = f.ignited ~= nil
    f.ignited = f.ignited == true
    f.cooled = (type(f.water) == "number" and f.water > 0) or (type(f.steam) == "number" and f.steam > 0)
    cooled = f.cooled
    t.online = t.production ~= nil
    result.laser.online = result.laser.filled ~= nil or result.laser.energy ~= nil
    result.matrix.online = result.matrix.capacity ~= nil
    result.sampleMs = os.epoch("utc") - started
    return result
end

local function below(value, limit)
    return type(value) == "number" and value < limit
end

local target = tonumber(settings.get(PREFIX .. "target")) or 0
local stopped = settings.get(PREFIX .. "stopped") == true
local throttled = false
local lost = false
local fuelLow = false
local lastIgnited
local lastSet

local function evenRate(value)
    value = math.floor(tonumber(value) or 0)
    if value % 2 == 1 then value = value + 1 end
    return math.max(0, math.min(MAX_INJECTION, value))
end

local function setRate(value)
    value = evenRate(value)
    local ok, err = invoke(devices.fusion, "setInjectionRate", value)
    if not ok then return false, err end
    lastSet = { value = value, at = os.clock() }
    if data then data.fusion.injection = value end
    return true
end

local function keepRate()
    local minimum = data and tonumber(data.fusion.minInjection)
    if not minimum then return nil end
    return evenRate(math.max(2, minimum + 2))
end

local function fuelText(f)
    return ("D %s T %s DT %s"):format(pct(f.deuterium), pct(f.tritium), pct(f.dtFuel))
end

local function lowFuel(f)
    local limit = get("minFuel")
    if not below(f.dtFuel, limit) then return false end
    return below(f.deuterium, limit) or below(f.tritium, limit)
end

local function energyLevel()
    if data.turbine.online and type(data.turbine.energy) == "number" then return data.turbine.energy, "turbine" end
    return data.fusion.energy, "reactor"
end

local function stateOf()
    local f = data.fusion
    if not f.online then return "NOT FOUND", colors.gray end
    if lost then return "IGNITION LOST", colors.red end
    if f.ignited then
        if fuelLow then return "LOW FUEL: " .. fuelText(f), colors.orange end
        if throttled then return "SAVING FUEL", colors.yellow end
        return "RUNNING", colors.lime
    end
    if (f.injection or 0) <= 0 then return "STOPPED", colors.lightGray end
    return "NOT IGNITED", colors.lightGray
end

local function detailOf()
    local f = data.fusion
    if not f.online then return nil end
    if lost then return ("plasma %s, ignite with the laser above %s"):format(kelvin(f.plasma), kelvin(f.ignition)) end
    if f.ignited then
        if throttled then
            local level, source = energyLevel()
            return ("%s energy %s, injection %s instead of %s"):format(source, pct(level), short(f.injection), short(target))
        end
        return nil
    end
    if (f.injection or 0) <= 0 then return target > 0 and ("start sets injection %d"):format(target) or "set an injection rate" end
    local laser = data.laser.online and (", laser " .. pct(data.laser.filled)) or ""
    if not f.hohlraum then return "put a filled hohlraum in the reactor, then fire the laser" .. laser end
    if not f.hohlraumFull then return ("the hohlraum holds %s of %d D-T fuel, fill it first%s"):format(short(f.hohlraumFuel), HOHLRAUM_FUEL, laser) end
    return ("plasma %s, ignite with the laser above %s%s"):format(kelvin(f.plasma), kelvin(f.ignition), laser)
end

local function tick()
    if os.clock() - lastScan > RESCAN_SECONDS and not (data and data.fusion.online and data.laser.online and data.matrix.online) then findDevices() end
    data = sample()
    local f = data.fusion
    if not f.online then return end

    if lastSet and os.clock() - lastSet.at > EXTERNAL_GRACE then lastSet = nil end
    local injection = f.injection
    if type(injection) == "number" and not lastSet then
        local expected = (stopped and 0) or (throttled and keepRate()) or target
        if injection ~= expected and not (target == 0 and injection == 0) then
            if injection == 0 then
                stopped = true
                set("stopped", true)
                throttled = false
                addEvent("injection set to 0 outside the program", colors.orange)
            else
                target, stopped, throttled = injection, false, false
                set("target", target)
                set("stopped", false)
                addEvent(("injection set to %d outside the program"):format(injection), colors.lightBlue)
            end
        end
    end

    if lastIgnited ~= nil and f.ignited ~= lastIgnited then
        if f.ignited then
            lost = false
            addEvent(("ignited, plasma %s"):format(kelvin(f.plasma)), colors.lime)
        elseif (f.injection or 0) > 0 then
            lost = true
            addEvent(("ignition lost, plasma %s, %s"):format(kelvin(f.plasma), fuelText(f)), colors.red)
        else
            addEvent("reaction stopped", colors.orange)
        end
    end
    lastIgnited = f.ignited
    if lost and (f.injection or 0) <= 0 then lost = false end

    local low = lowFuel(f)
    if low ~= fuelLow then
        fuelLow = low
        addEvent((low and "fuel low: " or "fuel ok again: ") .. fuelText(f), low and colors.orange or colors.lime)
    end

    local level = energyLevel()
    if throttled then
        if stopped or not get("saveFuel") or not f.ignited or not (type(level) == "number" and level > get("resumeEnergy")) then
            throttled = false
            if not stopped and target > 0 and setRate(target) then
                addEvent(("full rate again, injection %d"):format(target), colors.lime)
            end
        end
    elseif get("saveFuel") and f.ignited and not stopped and type(level) == "number" and level >= get("maxEnergy") then
        local keep = keepRate()
        if keep and keep < (f.injection or 0) and setRate(keep) then
            throttled = true
            addEvent(("energy %s, saving fuel with injection %d"):format(pct(level), keep), colors.yellow)
        end
    end
end

local CSV_COLUMNS = {
    { "ignited", "fusion", "ignited" }, { "plasma", "fusion", "plasma" }, { "case", "fusion", "case" },
    { "injection", "fusion", "injection" }, { "production", "fusion", "production" }, { "dtFuel", "fusion", "dtFuel" },
    { "deuterium", "fusion", "deuterium" }, { "tritium", "fusion", "tritium" }, { "water", "fusion", "water" },
    { "steam", "fusion", "steam" }, { "energy", "fusion", "energy" }, { "turbineProduction", "turbine", "production" },
    { "turbineEnergy", "turbine", "energy" }, { "throttled" }, { "readMs" },
}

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
        for _, column in ipairs(CSV_COLUMNS) do names[#names + 1] = column[1] end
        file.writeLine(table.concat(names, ","))
    end
    local values = { localDate("%Y-%m-%d %H:%M:%S") }
    for _, column in ipairs(CSV_COLUMNS) do
        local value
        if column[1] == "throttled" then
            value = throttled
        elseif column[1] == "readMs" then
            value = data.sampleMs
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

local function settingsList()
    local list = {}
    for _, entry in ipairs(LIMITS) do
        list[#list + 1] = { key = entry.key, label = entry.label, value = shown(entry, get(entry.key)), hint = HINTS[entry.kind] }
    end
    return list
end

local function valueLines()
    if not data then return { "no data yet" } end
    local lines = {}
    for _, group in ipairs({ "fusion", "turbine", "laser", "matrix" }) do
        local keys = {}
        for key in pairs(data[group]) do keys[#keys + 1] = key end
        table.sort(keys)
        local parts = {}
        for _, key in ipairs(keys) do parts[#parts + 1] = key .. "=" .. csvValue(data[group][key]) end
        lines[#lines + 1] = group .. ": " .. table.concat(parts, " ")
    end
    lines[#lines + 1] = "read time " .. tostring(data.sampleMs) .. " ms"
    return lines
end

local function controlLines()
    local state = data and select(1, stateOf()) or "?"
    return {
        ("state %s, detail %s"):format(state, tostring(data and detailOf())),
        ("target %d, stopped %s, throttled %s, lost %s, fuel low %s, water cooled %s"):format(target, tostring(stopped), tostring(throttled),
            tostring(lost), tostring(fuelLow), tostring(cooled)),
        ("devices fusion=%s turbine=%s matrix=%s laser=%s relay=%s, modem %s, laser side %s"):format(tostring(devices.fusion ~= nil), tostring(devices.turbine ~= nil), tostring(devices.matrix ~= nil),
            tostring(devices.laser and peripheral.getName(devices.laser)), tostring(devices.relay and peripheral.getName(devices.relay)), tostring(modemSide),
            tostring(settings.get(PREFIX .. "laserSide"))),
        "last error " .. tostring(lastError),
    }
end

local function uploadLogs()
    local ok, config = pcall(dofile, "/config.lua")
    if not ok or type(config) ~= "table" or type(config.pasteText) ~= "function" then return false, "config.lua outdated" end
    local out = { "===== fusion " .. tostring(os.getComputerLabel() or os.getComputerID()) .. " v" .. version .. " =====" }
    for _, text in ipairs(controlLines()) do out[#out + 1] = text end
    for _, entry in ipairs(settingsList()) do out[#out + 1] = entry.label .. ": " .. entry.value end
    out[#out + 1] = "===== current values ====="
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
        local header = readFile(DATA_FILE)
        header = header and header:match("^[^\n]+")
        if header and csv:sub(1, #header) ~= header then out[#out + 1] = header end
        out[#out + 1] = csv
    end
    local uploaded, code = config.pasteText(table.concat(out, "\n"), "fusionlog")
    if not uploaded then return false, tostring(code) end
    addEvent("log uploaded, pastebin code " .. code, colors.lightBlue)
    return true, code
end

local function diagText()
    local ok, config = pcall(dofile, "/config.lua")
    if not ok or type(config) ~= "table" or type(config.diagText) ~= "function" then return nil end
    return config.diagText("fusion", {
        { "control", controlLines },
        { "settings", function()
            local lines = {}
            for _, entry in ipairs(settingsList()) do lines[#lines + 1] = entry.label .. ": " .. entry.value end
            return lines
        end },
        { "current values", valueLines },
        { "hohlraum slot", function() return config.serialize(call(devices.fusion, "getHohlraum")) end },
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
        if value > 1 then value = value / 100 end
        if value > 1 then return false, "0 to 100 expected" end
    end
    set(key, value)
    local text = entry.label .. " = " .. shown(entry, value)
    addEvent(text, colors.lightBlue)
    return true, text
end

local function laserSignal(on)
    local name = devices.laser and peripheral.getName(devices.laser)
    local side = settings.get(PREFIX .. "laserSide")
    if name and SIDES[name] and redstone then
        redstone.setOutput(name, on)
        return true
    end
    if devices.relay then
        if SIDES[side] then
            devices.relay.setOutput(side, on)
        else
            for each in pairs(SIDES) do devices.relay.setOutput(each, on) end
        end
        return true
    end
    if SIDES[side] and redstone then
        redstone.setOutput(side, on)
        return true
    end
    return false, "no redstone path to the laser, put the computer next to it or add a redstone relay"
end

local function commandLaser(who, force)
    if not devices.laser then return false, "no laser amplifier connected" end
    if not (data and data.fusion.online) then return false, "reactor not found" end
    if data.fusion.ignited then return false, "already ignited" end
    if not force and not data.fusion.hohlraum then return false, "no hohlraum in the reactor, put a filled one in (laser force fires anyway)" end
    if not force and not data.fusion.hohlraumFull then
        return false, ("the hohlraum holds %s of %d D-T fuel, fill it first (laser force fires anyway)"):format(short(data.fusion.hohlraumFuel), HOHLRAUM_FUEL)
    end
    local direct = laserSignal(false)
    if direct then
        local mode = data.laser.redstone
        if type(mode) == "string" and mode ~= "HIGH" then
            local ok = invoke(devices.laser, "setRedstoneMode", "HIGH")
            if not ok then return false, "set the redstone control of the laser to high in its GUI" end
            addEvent("laser redstone control set to high", colors.lightBlue)
        end
        laserSignal(true)
    else
        if not invoke(devices.laser, "setRedstoneMode", "DISABLED") then return false, "no redstone path to the laser and its redstone control can not be changed" end
        set("laserFiring", true)
    end
    addEvent(("laser fired by %s, laser %s%s"):format(who, pct(data.laser.filled), direct and "" or " (redstone control off while firing)"), colors.yellow)
    local started = os.clock()
    local ok, err = pcall(function()
        while os.clock() - started < FIRE_SECONDS and not data.fusion.ignited do sleep(0.25) end
    end)
    if direct then
        laserSignal(false)
    else
        invoke(devices.laser, "setRedstoneMode", "HIGH")
        set("laserFiring", false)
    end
    if not ok then error(err, 0) end
    if data.fusion.ignited then
        lost = false
        return true, ("ignited, plasma %s"):format(kelvin(data.fusion.plasma))
    end
    local text = ("not ignited, plasma %s of %s, laser %s"):format(kelvin(data.fusion.plasma), kelvin(data.fusion.ignition), pct(data.laser.filled))
    addEvent(text, colors.orange)
    return false, text
end

local function commandInjection(value, who)
    value = tonumber(value)
    if not value or value < 0 then return false, "number expected" end
    value = evenRate(value)
    local ok, err = setRate(value)
    if not ok then return false, "failed: " .. tostring(err) end
    throttled = false
    if value > 0 then
        target, stopped = value, false
        set("target", target)
        set("stopped", false)
    else
        stopped = true
        set("stopped", true)
    end
    addEvent(("injection %d by %s"):format(value, who), colors.lightBlue)
    return true, ("injection rate %d"):format(value)
end

local function commandStart(who)
    if target <= 0 then return false, "no injection rate yet, set one with injection <n>" end
    local ok, err = setRate(target)
    if not ok then return false, "failed: " .. tostring(err) end
    stopped, throttled = false, false
    set("stopped", false)
    addEvent(("started by %s, injection %d"):format(who, target), colors.lime)
    if data and not data.fusion.ignited then return true, ("injection %d, ignite it with the laser"):format(target) end
    return true, ("injection %d"):format(target)
end

local function commandStop(who)
    local ok, err = setRate(0)
    if not ok then return false, "failed: " .. tostring(err) end
    stopped, throttled, lost = true, false, false
    set("stopped", true)
    addEvent("stopped by " .. who .. ", injection 0", colors.orange)
    return true, "injection 0, the reaction dies down and needs the laser to start again"
end

local function statusMessage()
    local state, color = stateOf()
    local sent = {}
    for i = 1, math.min(SENT_EVENTS, #events) do sent[i] = events[i] end
    return {
        type = "status",
        kind = "fusion",
        id = os.getComputerID(),
        label = os.getComputerLabel(),
        version = version,
        state = state,
        stateColor = color,
        detail = detailOf(),
        target = target,
        stopped = stopped,
        throttled = throttled,
        saveFuel = get("saveFuel"),
        fusion = data.fusion,
        turbine = data.turbine,
        laser = data.laser,
        matrix = data.matrix.online and data.matrix or nil,
        events = sent,
        sampleMs = data.sampleMs,
        time = os.epoch("utc"),
    }
end

local KNOWN = {
    status = true, start = true, stop = true, injection = true, rate = true, burn = true, set = true, laser = true, ignite = true,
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
    elseif command == "start" then
        respond(id, command, commandStart(who))
    elseif command == "stop" then
        respond(id, command, commandStop(who))
    elseif command == "injection" or command == "rate" or command == "burn" then
        respond(id, command, commandInjection(message.value, who))
    elseif command == "laser" or command == "ignite" then
        local force = message.force == true or message.value == "force"
        respond(id, command, commandLaser(who, force))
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
    local title = " " .. (os.getComputerLabel() or "Fusion")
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
    local f, t = data.fusion, data.turbine
    local y = 4
    if not modemSide then
        line(y, "No wireless modem: remote and gateway", colors.orange)
        line(y + 1, "can not reach this computer.", colors.orange)
        y = y + 2
    end
    line(y, ("Plasma %s (ignition %s)  case %s"):format(kelvin(f.plasma), kelvin(f.ignition), kelvin(f.case)), colors.white)
    line(y + 1, ("Injection %s (target %d, min %s)  %s FE/t"):format(short(f.injection), target, short(f.minInjection), short(f.production)), colors.white)
    line(y + 2, ("  fuel %s  energy %s  %s"):format(fuelText(f), pct(f.energy), f.cooled and ("water " .. pct(f.water) .. " steam " .. pct(f.steam)) or "air cooled"), colors.lightGray)
    if t.online then
        line(y + 3, ("Turbine %s FE/t  energy %s  steam %s"):format(short(t.production), pct(t.energy), pct(t.steam)), colors.white)
    else
        line(y + 3, "Turbine not connected", colors.gray)
    end
    if data.laser.online then
        line(y + 4, ("Laser %s (%s FE), fires from %s, redstone %s"):format(pct(data.laser.filled), short(data.laser.energy), short(data.laser.minThreshold),
            tostring(data.laser.redstone)), colors.white)
    else
        line(y + 4, "Laser not connected", colors.gray)
    end
    y = y + 1
    line(y + 4, ("Save fuel %s at %s  read %dms"):format(get("saveFuel") and "on" or "off", pct(get("maxEnergy")), data.sampleMs or 0), colors.gray)
    local top = y + 6
    for i = 1, h - top do
        local event = events[i]
        if event then line(top + i - 1, event.t .. " " .. event.text, event.color) end
    end
    line(h, "R rate S start X stop I laser F save L P N G U", colors.lightGray)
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
            if key == "r" then
                local value = ask("Injection rate", "even number 0 to " .. MAX_INJECTION)
                if value and value ~= "" then commandInjection(value, "terminal") end
            elseif key == "s" then
                commandStart("terminal")
            elseif key == "x" then
                commandStop("terminal")
            elseif key == "i" then
                term.clear()
                term.setCursorPos(1, 1)
                print("Firing the laser...")
                local ok, text = commandLaser("terminal")
                print(text)
                sleep(2)
            elseif key == "f" then
                applySetting("saveFuel", not get("saveFuel"))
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
pcall(laserSignal, false)
if settings.get(PREFIX .. "laserFiring") and devices.laser then
    invoke(devices.laser, "setRedstoneMode", "HIGH")
    set("laserFiring", false)
end
data = sample()
if data.fusion.online then
    lastIgnited = data.fusion.ignited
    if type(data.fusion.injection) == "number" and data.fusion.injection > 0 then
        target, stopped = data.fusion.injection, false
        set("target", target)
        set("stopped", false)
    end
end
addEvent("program started" .. (data.fusion.online and (data.fusion.ignited and ", reactor ignited" or ", reactor not ignited") or ", reactor not found"), colors.white)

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
pcall(laserSignal, false)
term.setBackgroundColor(colors.black)
term.setTextColor(colors.white)
term.clear()
term.setCursorPos(1, 1)
if not ok and err == TERMINATED then
    pcall(addEvent, "program terminated", colors.orange)
    print("Program stopped, the reactor keeps its injection rate.")
    print("Run fusion to start it again.")
    return
end
pcall(addEvent, "program crashed: " .. tostring(err), colors.red)
print("Program crashed:")
print(tostring(err))
print("Rebooting in 5 seconds...")
sleep(5)
os.reboot()
