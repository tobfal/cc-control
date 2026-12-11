local timeOk, timeConfig = pcall(dofile, "/config.lua")
local function localDate(format)
    if timeOk and type(timeConfig) == "table" and type(timeConfig.date) == "function" then return timeConfig.date(format) end
    return os.date("!" .. format, math.floor(os.epoch("local") / 1000))
end
local VIEW_KEY = "fission"
local VIEW_NAMES = { turtles = true, fission = true, me = true }
local hostArgs = { ... }
local host = hostArgs[1] == "hosted" and type(displayHost) == "table" and displayHost or nil
if not host and fs.exists("/display.lua") then
    if settings.get("display.view") == nil then
        settings.set("display.view", VIEW_KEY)
        settings.save()
    end
    local startup = fs.open("/startup.lua", "w")
    startup.write('shell.run("/display")\n')
    startup.close()
    shell.run("/display")
    return
end
local leaveView

local BASE_PROTOCOL = "reactor"
local FUSION_BASE = "fusion"
local MATRIX_BASE = "matrix"
local matrices = {}
local PREFIX = "reactordisplay."
local SAMPLE_SECONDS = 10
local HISTORY_SIZE = 720
local OFFLINE_SECONDS = 15
local UPDATE_CHECK = 1800
local DATA_FILE = "/reactordisplay.dat"

local version = "?"
do
    local ok, config = pcall(dofile, "/config.lua")
    if ok and type(config) == "table" then version = tostring(config.version) end
end

local monitor = peripheral.find("monitor")
if not monitor then
    print("No monitor found. Attach an advanced monitor.")
    return
end

local function selfUpdate(force)
    local ok, config = pcall(dofile, "/config.lua")
    if not ok or type(config) ~= "table" or type(config.selfUpdate) ~= "function" then return nil, "config.lua missing or outdated" end
    return config.selfUpdate("display", force)
end

if not host and selfUpdate(false) then os.reboot() end

local modemSide
for _, name in ipairs(peripheral.getNames()) do
    if peripheral.hasType(name, "modem") and peripheral.call(name, "isWireless") then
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

local function protocol(base)
    local group = settings.get("strip.group")
    if type(group) == "string" and group ~= "" then return (base or BASE_PROTOCOL) .. ":" .. group end
    return base or BASE_PROTOCOL
end

local function now()
    return os.epoch("utc") / 1000
end

monitor.setTextScale(0.5)
local mw, mh = monitor.getSize()
local win = window.create(monitor, 1, 1, mw, mh, false)

local reactors = {}
local selected
local powerHistory = {}
local buttons = {}
local blink = false

local function saveData()
    local file = fs.open(DATA_FILE, "w")
    if not file then return end
    local history = {}
    for id, entry in pairs(reactors) do history[id] = entry.history end
    history.power = powerHistory
    file.write(textutils.serialize(history, { compact = true }))
    file.close()
end

local function loadData()
    if not fs.exists(DATA_FILE) then return end
    local file = fs.open(DATA_FILE, "r")
    if not file then return end
    local history = textutils.unserialize(file.readAll() or "")
    file.close()
    if type(history) ~= "table" then return end
    for id, list in pairs(history) do
        if id == "power" then
            if type(list) == "table" then powerHistory = list end
        elseif type(list) == "table" then
            reactors[id] = { history = list, seen = 0 }
        end
    end
end

local function remember(id, message)
    if type(message) == "table" and message.type == "status" and message.kind == "matrix" then
        matrices[id] = { status = message, seen = now() }
        return true
    end
    if type(message) ~= "table" or message.type ~= "status" or (message.kind ~= "reactor" and message.kind ~= "fusion") then return false end
    local entry = reactors[id]
    if not entry then
        entry = { history = {} }
        reactors[id] = entry
    end
    entry.status = message
    entry.kind = message.kind
    entry.seen = now()
    local last = entry.history[#entry.history]
    if last and now() - last.t < SAMPLE_SECONDS then return true end
    local t = message.turbine or {}
    if message.kind == "fusion" then
        local f = message.fusion or {}
        local power = (t.online and t.production) or f.production or 0
        entry.history[#entry.history + 1] = {
            t = now(), plasma = f.plasma or 0, case = f.case or 0, injection = f.injection or 0, production = power,
        }
    else
        local r = message.reactor or {}
        entry.history[#entry.history + 1] = {
            t = now(),
            temp = r.temp or 0,
            burn = r.actual or 0,
            heating = r.heating or 0,
            production = t.production or 0,
            usage = t.usage or 0,
            energy = (t.energy or 0) * 100,
        }
    end
    if #entry.history > HISTORY_SIZE then table.remove(entry.history, 1) end
    return true
end

local function sortedIds()
    local ids = {}
    for id, entry in pairs(reactors) do
        if entry.status then ids[#ids + 1] = id end
    end
    table.sort(ids, function(a, b)
        local ka, kb = reactors[a].kind == "fusion" and 1 or 2, reactors[b].kind == "fusion" and 1 or 2
        if ka ~= kb then return ka < kb end
        return a < b
    end)
    return ids
end

local function powerOf(entry)
    local status = entry.status or {}
    local t = status.turbine or {}
    if entry.kind == "fusion" then
        local f = status.fusion or {}
        return (t.online and t.production) or f.production or 0
    end
    return t.production or 0
end

local function fill(x, y, w, h, bg)
    win.setBackgroundColor(bg)
    for row = y, y + h - 1 do
        if row >= 1 and row <= mh then
            win.setCursorPos(x, row)
            win.write(string.rep(" ", math.max(0, math.min(w, mw - x + 1))))
        end
    end
end

local viewButton

local function text(x, y, value, fg, bg)
    if y < 1 or y > mh or x > mw then return end
    win.setCursorPos(x, y)
    win.setTextColor(fg or colors.white)
    win.setBackgroundColor(bg or colors.black)
    win.write(tostring(value):sub(1, mw - x + 1))
end

viewButton = function(x, y, bg)
    if not host then return end
    local label = "[ View ]"
    text(x, y, label, colors.yellow, bg)
    buttons[#buttons + 1] = { x1 = x, y1 = y, x2 = x + #label - 1, y2 = y, action = function() leaveView = "choose" end }
end

local function clip(value, width)
    value = tostring(value)
    if #value <= width then return value end
    if width <= 2 then return value:sub(1, width) end
    return value:sub(1, width - 2) .. ".."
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
    return ("%dh%02dm"):format(math.floor(seconds / 3600), math.floor(seconds % 3600 / 60))
end

local function bar(x, y, w, ratio, color)
    if w <= 0 then return end
    ratio = math.max(0, math.min(1, type(ratio) == "number" and ratio or 0))
    local filled = math.floor(w * ratio + 0.5)
    fill(x, y, w, 1, colors.gray)
    if filled > 0 then fill(x, y, filled, 1, color) end
end

local function graph(x, y, w, h, history, field, color, title, unit, scale)
    fill(x, y, w, h, colors.black)
    if w < 4 or h < 2 then return end
    if #history == 0 then
        text(x, y, title, colors.white)
        text(x, y + 1, "no data yet", colors.gray)
        return
    end
    local plotY, rows = y + 1, h - 1
    local pw, ph = w * 2, rows * 3
    local first = math.max(1, #history - pw + 1)
    local values = {}
    for i = first, #history do values[#values + 1] = history[i][field] or 0 end
    local hi = 0
    for _, value in ipairs(values) do hi = math.max(hi, value) end
    if scale then hi = math.max(hi, scale) end
    if hi <= 0 then hi = 1 end
    local heights = {}
    local offset = pw - #values
    for i, value in ipairs(values) do
        heights[offset + i] = value > 0 and math.max(1, math.floor(value / hi * ph + 0.5)) or 0
    end
    local on, off = colors.toBlit(color), colors.toBlit(colors.black)
    local weights = { 1, 2, 4, 8, 16 }
    for row = 0, rows - 1 do
        local chars, fgs, bgs = {}, {}, {}
        for col = 0, w - 1 do
            local pixels = {}
            for py = 0, 2 do
                local fromBottom = ph - (row * 3 + py)
                for px = 0, 1 do
                    pixels[#pixels + 1] = (heights[col * 2 + px + 1] or 0) >= fromBottom
                end
            end
            local invert = pixels[6]
            local code = 128
            for i = 1, 5 do
                if pixels[i] ~= invert then code = code + weights[i] end
            end
            chars[#chars + 1] = string.char(code)
            fgs[#fgs + 1] = invert and off or on
            bgs[#bgs + 1] = invert and on or off
        end
        if plotY + row <= mh then
            win.setCursorPos(x, plotY + row)
            win.blit(table.concat(chars), table.concat(fgs), table.concat(bgs))
        end
    end
    local head = ("%s %s%s"):format(title, short(values[#values]), unit or "")
    text(x, y, clip(head, w), colors.white)
    local right = "max " .. short(hi) .. "  " .. duration(history[#history].t - history[first].t)
    if #head + #right + 2 <= w then text(x + w - #right, y, right, colors.lightGray) end
end

local function row(x, y, w, label, value, color)
    text(x, y, clip(label, w), colors.lightGray)
    value = clip(value, math.max(1, w - #label - 1))
    text(x + w - #value, y, value, color or colors.white)
end

local function gauge(x, y, w, label, ratio, color, warn)
    row(x, y, w, label, pct(ratio), warn and colors.orange or colors.white)
    bar(x, y + 1, w, ratio, warn and colors.orange or color)
end

local function panel(x, y, w, title, online, titleColor)
    fill(x, y, w, 1, online and titleColor or colors.gray)
    text(x + 1, y, clip(title, w - 2), colors.black, online and titleColor or colors.gray)
    if not online then text(x, y + 2, "not found", colors.gray) end
end

local function drawReactor(status, x, y, w, h)
    local r = status.reactor or {}
    panel(x, y, w, "REACTOR", r.online, colors.cyan)
    if not r.online then return end
    local hot = type(r.temp) == "number" and r.temp >= 1000
    row(x, y + 2, w, "Temperature", short(r.temp) .. "K", hot and colors.red or colors.white)
    row(x, y + 3, w, "Damage", short(r.damage) .. "%", (r.damage or 0) > 0 and colors.red or colors.lime)
    row(x, y + 4, w, "Burn rate", ("%s / %s"):format(short(r.actual), short(r.maxBurn)))
    row(x, y + 5, w, "Set to", short(r.burn) .. " mB/t", colors.lightGray)
    row(x, y + 6, w, "Heating", short(r.heating) .. " mB/t")
    local gy = y + 8
    if gy + 7 <= y + h then
        gauge(x, gy, w, "Fuel", r.fuel, colors.lime, (r.fuel or 1) < 0.1)
        gauge(x, gy + 2, w, "Coolant", r.coolant, colors.lightBlue, (r.coolant or 1) < 0.3)
        gauge(x, gy + 4, w, "Hot coolant", r.heated, colors.orange, (r.heated or 0) > 0.7)
        gauge(x, gy + 6, w, "Waste", r.waste, colors.brown, (r.waste or 0) > 0.7)
    else
        row(x, gy, w, "Fuel / Coolant", pct(r.fuel) .. " / " .. pct(r.coolant))
        row(x, gy + 1, w, "Hot / Waste", pct(r.heated) .. " / " .. pct(r.waste))
    end
end

local function drawBoiler(status, x, y, w, h)
    local b = status.boiler or {}
    panel(x, y, w, "BOILER", b.online, colors.lightBlue)
    if not b.online then return end
    row(x, y + 2, w, "Boil rate", short(b.boil) .. " mB/t")
    row(x, y + 3, w, "Max boil", short(b.maxBoil) .. " mB/t", colors.lightGray)
    row(x, y + 4, w, "Temperature", short(b.temp) .. "K")
    local gy = y + 6
    if gy + 7 <= y + h then
        gauge(x, gy, w, "Water", b.water, colors.blue, (b.water or 1) < 0.3)
        gauge(x, gy + 2, w, "Steam", b.steam, colors.lightGray, (b.steam or 0) > 0.8)
        gauge(x, gy + 4, w, "Hot coolant", b.heated, colors.orange)
        gauge(x, gy + 6, w, "Cooled coolant", b.cooled, colors.cyan)
    else
        row(x, gy, w, "Water / Steam", pct(b.water) .. " / " .. pct(b.steam))
    end
end

local function drawTurbine(status, x, y, w, h)
    local t = status.turbine or {}
    panel(x, y, w, "TURBINE", t.online, colors.yellow)
    if not t.online then return end
    row(x, y + 2, w, "Production", short(t.production) .. " FE/t", colors.lime)
    row(x, y + 3, w, "Max production", short(t.maxProduction) .. " FE/t", colors.lightGray)
    row(x, y + 4, w, "Flow", ("%s / %s"):format(short(t.flow), short(t.maxFlow)))
    row(x, y + 5, w, "Stored", short(t.stored) .. " FE")
    local gy = y + 8
    if gy + 3 <= y + h then
        gauge(x, gy, w, "Energy", t.energy, colors.lime)
        gauge(x, gy + 2, w, "Steam", t.steam, colors.lightGray, (t.steam or 0) > 0.8)
    else
        row(x, gy, w, "Energy / Steam", pct(t.energy) .. " / " .. pct(t.steam))
    end
end

local function kelvin(value)
    if type(value) ~= "number" then return "?K" end
    return short(value) .. "K"
end

local function drawFusionCore(status, x, y, w, h)
    local f = status.fusion or {}
    panel(x, y, w, "FUSION REACTOR", f.online, colors.orange)
    if not f.online then return end
    row(x, y + 2, w, "Plasma", kelvin(f.plasma), f.ignited and colors.lime or colors.white)
    row(x, y + 3, w, "Ignition at", kelvin(f.ignition), colors.lightGray)
    row(x, y + 4, w, "Case", kelvin(f.case))
    row(x, y + 5, w, "Injection", ("%s (target %s)"):format(short(f.injection), short(status.target)))
    row(x, y + 6, w, "Minimum", short(f.minInjection), colors.lightGray)
    if y + 7 < y + h then row(x, y + 7, w, "Cooling", f.cooled and "water" or "air", colors.lightGray) end
end

local function drawFusionFuel(status, x, y, w, h)
    local f = status.fusion or {}
    panel(x, y, w, "FUEL", f.online, colors.lime)
    if not f.online then return end
    local hohlraum = not f.hohlraum and "none" or (f.hohlraumFull == false and ("fuel " .. short(f.hohlraumFuel)) or "full")
    row(x, y + 2, w, "Hohlraum", hohlraum, f.hohlraum and colors.white or colors.lightGray)
    local gy = y + 4
    if gy + 5 <= y + h then
        gauge(x, gy, w, "Deuterium", f.deuterium, colors.red, (f.deuterium or 1) < 0.1)
        gauge(x, gy + 2, w, "Tritium", f.tritium, colors.lightBlue, (f.tritium or 1) < 0.1)
        gauge(x, gy + 4, w, "D-T fuel", f.dtFuel, colors.purple)
    else
        row(x, y + 3, w, "D / T / DT", ("%s / %s / %s"):format(pct(f.deuterium), pct(f.tritium), pct(f.dtFuel)))
    end
end

local function drawFusionPower(status, x, y, w, h)
    local f, t, l = status.fusion or {}, status.turbine or {}, status.laser or {}
    panel(x, y, w, "POWER AND LASER", f.online, colors.yellow)
    if not f.online then return end
    local power = (t.online and t.production) or f.production
    row(x, y + 2, w, "Production", short(power) .. " FE/t", colors.lime)
    local ry = y + 3
    if t.online then
        row(x, ry, w, "Turbine energy", pct(t.energy))
        ry = ry + 1
    end
    if l.online then
        row(x, ry, w, "Laser redstone", tostring(l.redstone), colors.lightGray)
        if ry + 2 <= y + h then
            gauge(x, ry + 1, w, "Laser charge", l.filled, colors.cyan)
        else
            row(x, ry + 1, w, "Laser charge", pct(l.filled))
        end
    else
        row(x, ry, w, "Laser", "not connected", colors.gray)
    end
end

local function stateColors(entry)
    local status = entry.status
    local quiet = now() - entry.seen
    local state, color = tostring(status.state or "?"), status.stateColor or colors.white
    if quiet > OFFLINE_SECONDS then state, color = "NO SIGNAL " .. duration(quiet), colors.gray end
    local fg = colors.black
    if color == colors.red and blink then color, fg = colors.black, colors.red end
    return state, color, fg
end

local function drawSectionHeader(id, entry, y)
    local status = entry.status
    local state, color, fg = stateColors(entry)
    local name = status.label or ("Reactor #" .. id)
    local kind = entry.kind == "fusion" and "fusion" or "fission"
    fill(1, y, mw, 2, color)
    local head = name .. ": " .. state
    text(2, y, clip(head, mw - 20), fg, color)
    local right = ("%s v%s "):format(kind, tostring(status.version or "?"))
    text(mw - #right + 1, y, right, fg, color)
    if status.detail then text(2, y + 1, clip(status.detail, mw - 2), fg, color) end
end

local function drawEvents(status, x, y, w, h)
    text(x, y, "Events", colors.white)
    local list = type(status.events) == "table" and status.events or {}
    for i = 1, h - 1 do
        local event = list[i]
        if event then
            text(x, y + i, clip(tostring(event.t) .. " " .. tostring(event.text), w), event.color or colors.white)
        end
    end
end

local function maxOf(history, width, fields)
    local hi = 0
    for i = math.max(1, #history - width * 2 + 1), #history do
        for _, field in ipairs(fields) do hi = math.max(hi, history[i][field] or 0) end
    end
    return hi
end

local function drawSection(id, entry, y, h)
    local status = entry.status
    drawSectionHeader(id, entry, y)
    local top = y + 3
    local gap = 2
    local colW = math.floor((mw - 2 - gap * 2) / 3)
    local panelH = math.min(16, math.max(9, h - 10))
    if entry.kind == "fusion" then
        drawFusionCore(status, 2, top, colW, panelH)
        drawFusionFuel(status, 2 + colW + gap, top, colW, panelH)
        drawFusionPower(status, 2 + (colW + gap) * 2, top, colW, panelH)
    else
        drawReactor(status, 2, top, colW, panelH)
        drawBoiler(status, 2 + colW + gap, top, colW, panelH)
        drawTurbine(status, 2 + (colW + gap) * 2, top, colW, panelH)
    end
    local gy = top + panelH + 1
    local bottom = y + h - 1
    local eventsW = math.max(24, math.floor(mw * 0.28))
    local graphW = mw - eventsW - 4
    local graphH = math.floor((bottom - gy + 1) / 2)
    if graphH >= 3 and graphW >= 20 then
        local half = math.floor((graphW - 2) / 2)
        local history = entry.history
        if entry.kind == "fusion" then
            local heat = maxOf(history, half, { "plasma", "case" })
            graph(2, gy, half, graphH, history, "plasma", colors.red, "Plasma", "K", heat)
            graph(4 + half, gy, half, graphH, history, "case", colors.orange, "Case", "K", heat)
            graph(2, gy + graphH, half, graphH, history, "injection", colors.yellow, "Injection", "", 98)
            graph(4 + half, gy + graphH, half, graphH, history, "production", colors.lime, "Production", " FE/t")
        else
            graph(2, gy, half, graphH, history, "temp", colors.red, "Temperature", "K")
            graph(4 + half, gy, half, graphH, history, "burn", colors.orange, "Burn rate", " mB/t")
            graph(2, gy + graphH, half, graphH, history, "production", colors.lime, "Production", " FE/t")
            graph(4 + half, gy + graphH, half, graphH, history, "energy", colors.yellow, "Turbine energy", "%", 100)
        end
        drawEvents(status, mw - eventsW, gy, eventsW, bottom - gy + 1)
    elseif bottom - gy >= 1 then
        drawEvents(status, 2, gy, mw - 2, bottom - gy + 1)
    end
end

local function totals()
    local result = { production = 0, reactors = 0 }
    local fusionSeen, turbineUsage = false, nil
    for id, entry in pairs(reactors) do
        if entry.status and now() - entry.seen <= OFFLINE_SECONDS then
            result.reactors = result.reactors + 1
            result.production = result.production + powerOf(entry)
            local t = entry.status.turbine or {}
            if entry.kind == "fusion" then fusionSeen = true end
            if entry.kind ~= "fusion" and t.online and type(t.usage) == "number" then turbineUsage = (turbineUsage or 0) + t.usage end
            local m = entry.status.matrix
            if not result.matrix and type(m) == "table" and m.online then result.matrix = m end
        end
    end
    for _, entry in pairs(matrices) do
        local own = entry.status.matrix
        if now() - entry.seen <= OFFLINE_SECONDS and type(own) == "table" and own.online then result.matrix = own end
    end
    local m = result.matrix
    if m then
        result.usage = m.output
        if type(m.input) == "number" and type(m.output) == "number" then result.net = m.input - m.output end
        result.source = "battery output"
    elseif not fusionSeen and turbineUsage then
        result.usage = turbineUsage
        result.net = result.production - turbineUsage
        result.source = "fission turbine"
    end
    return result
end

local function recordPower(sum)
    if sum.reactors == 0 then return end
    local last = powerHistory[#powerHistory]
    if last and now() - last.t < SAMPLE_SECONDS then return end
    powerHistory[#powerHistory + 1] = {
        t = now(), production = sum.production, usage = sum.usage or 0,
        battery = sum.matrix and type(sum.matrix.energy) == "number" and sum.matrix.energy * 100 or 0,
    }
    if #powerHistory > HISTORY_SIZE then table.remove(powerHistory, 1) end
end

local function signed(value)
    if type(value) ~= "number" then return "?" end
    return (value >= 0 and "+" or "") .. short(value)
end

local function drawTitle(title, back)
    fill(1, 1, mw, 1, colors.blue)
    text(2, 1, title, colors.white, colors.blue)
    local right = ("display v%s  %s "):format(version, localDate("%H:%M"))
    text(mw - #right + 1, 1, right, colors.lightGray, colors.blue)
    viewButton(mw - #right - 9, 1, colors.blue)
    if back then
        local label = "[ Back ]"
        local x = mw - #right - (host and 20 or 10)
        text(x, 1, label, colors.yellow, colors.blue)
        buttons[#buttons + 1] = { x1 = x, y1 = 1, x2 = x + #label - 1, y2 = 1, action = function() selected = nil end }
    end
end

local function box(x, y, w, label, value, color, sub, subColor)
    text(x, y, clip(label, w), colors.lightGray)
    text(x, y + 1, clip(value, w), color or colors.white)
    if sub then text(x, y + 2, clip(sub, w), subColor or colors.gray) end
end

local function drawSummary(sum, y)
    local gap = 2
    local w = math.floor((mw - 2 - gap * 3) / 4)
    local x = 2
    box(x, y, w, "PRODUCTION", short(sum.production) .. " FE/t", colors.lime, ("%d reactor%s"):format(sum.reactors, sum.reactors == 1 and "" or "s"))
    x = x + w + gap
    if sum.usage then
        box(x, y, w, "USAGE", short(sum.usage) .. " FE/t", colors.orange, "from " .. sum.source)
    else
        box(x, y, w, "USAGE", "?", colors.gray, sum.matrix and "battery gives no output value" or "needs an induction matrix")
    end
    x = x + w + gap
    local m = sum.matrix
    local sub
    if m and type(sum.net) == "number" and type(m.stored) == "number" and type(m.capacity) == "number" then
        if sum.net > 0 and m.capacity > m.stored then
            sub = "full in " .. duration((m.capacity - m.stored) / sum.net / 20)
        elseif sum.net < 0 then
            sub = "empty in " .. duration(m.stored / -sum.net / 20)
        else
            sub = "steady"
        end
    end
    box(x, y, w, "NET", sum.net and (signed(sum.net) .. " FE/t") or "?", sum.net and (sum.net >= 0 and colors.lime or colors.red) or colors.gray, sub,
        sum.net and sum.net < 0 and colors.orange or colors.gray)
    x = x + w + gap
    if m then
        local low = type(m.energy) == "number" and m.energy < 0.1
        row(x, y, w, "BATTERY", pct(m.energy), low and colors.orange or colors.white)
        bar(x, y + 1, w, m.energy, low and colors.orange or colors.cyan)
        text(x, y + 2, clip(("%s of %s FE"):format(short(m.stored), short(m.capacity)), w), colors.gray)
    else
        box(x, y, w, "BATTERY", "not connected", colors.gray, "wired modem on an induction port")
    end
end

local function cardRow(x, y, w, label, value, color)
    row(x + 1, y, w - 2, label, value, color)
end

local function drawCard(id, entry, x, y, w, h)
    local status = entry.status
    local state, color, fg = stateColors(entry)
    fill(x, y, w, h, colors.black)
    fill(x, y, w, 1, color)
    local kind = entry.kind == "fusion" and "fusion" or "fission"
    text(x + 1, y, clip(status.label or ("Reactor #" .. id), w - #kind - 3), fg, color)
    text(x + w - #kind - 1, y, kind, fg, color)
    text(x + 1, y + 1, clip(state, w - 2), color == colors.black and colors.red or color)
    local ly = y + 3
    local function add(label, value, valueColor)
        if ly <= y + h - 2 then cardRow(x, ly, w, label, value, valueColor) end
        ly = ly + 1
    end
    add("Production", short(powerOf(entry)) .. " FE/t", colors.lime)
    if entry.kind == "fusion" then
        local f, l = status.fusion or {}, status.laser or {}
        add("Injection", ("%s (target %s)"):format(short(f.injection), short(status.target)))
        add("Plasma", kelvin(f.plasma), f.ignited and colors.white or colors.lightGray)
        add("Case", kelvin(f.case))
        add("Fuel D / T / DT", ("%s / %s / %s"):format(pct(f.deuterium), pct(f.tritium), pct(f.dtFuel)))
        if l.online then add("Laser", pct(l.filled)) end
    else
        local r, t = status.reactor or {}, status.turbine or {}
        add("Burn rate", ("%s / %s mB/t"):format(short(r.actual), short(r.maxBurn)))
        add("Temperature", kelvin(r.temp), type(r.temp) == "number" and r.temp >= 1000 and colors.red or colors.white)
        add("Damage", short(r.damage) .. "%", (r.damage or 0) > 0 and colors.red or colors.lime)
        add("Fuel / Waste", pct(r.fuel) .. " / " .. pct(r.waste))
        add("Turbine energy", pct(t.energy))
    end
    if status.detail and ly <= y + h - 2 then
        text(x + 1, ly, clip(status.detail, w - 2), colors.lightGray)
        ly = ly + 1
    end
    local free = y + h - 2 - ly
    if free >= 4 then graph(x + 1, ly + 1, w - 2, free, entry.history, "production", colors.lime, "Production", " FE/t") end
    local footer = ("v%s  tap for details"):format(tostring(status.version or "?"))
    text(x + 1, y + h - 1, clip(footer, w - 2), colors.gray)
    buttons[#buttons + 1] = { x1 = x, y1 = y, x2 = x + w - 1, y2 = y + h - 1, action = function() selected = id end }
end

local function drawOverview(sum)
    drawTitle("Power")
    local ids = sortedIds()
    if #ids == 0 then
        text(2, 3, "Waiting for a fission or fusion reactor...", colors.lightGray)
        local group = settings.get("strip.group")
        text(2, 5, "Group: " .. ((group and group ~= "") and group or "public"), colors.gray)
        return
    end
    drawSummary(sum, 3)
    local gy = 7
    local cardsMin = 11
    local graphH = math.max(0, math.min(14, mh - gy - cardsMin - 1))
    if graphH >= 4 then
        local gap = 2
        local gw = math.floor((mw - 2 - gap * 2) / 3)
        graph(2, gy, gw, graphH, powerHistory, "production", colors.lime, "Production", " FE/t")
        graph(2 + gw + gap, gy, gw, graphH, powerHistory, "usage", colors.orange, "Usage", " FE/t")
        graph(2 + (gw + gap) * 2, gy, gw, graphH, powerHistory, "battery", colors.cyan, "Battery", "%", 100)
        gy = gy + graphH + 1
    end
    local columns = math.max(1, math.min(#ids, math.floor((mw + 1) / 34)))
    local cardW = math.floor((mw + 1) / columns) - 1
    local rowsNeeded = math.ceil(#ids / columns)
    local cardH = math.max(cardsMin, math.floor((mh - gy + 1) / rowsNeeded) - 1)
    local hidden = 0
    for i, id in ipairs(ids) do
        local col = (i - 1) % columns
        local r = math.floor((i - 1) / columns)
        local x = 1 + col * (cardW + 1)
        local y = gy + r * (cardH + 1)
        if y + cardH - 1 <= mh then
            drawCard(id, reactors[id], x, y, cardW, cardH)
        else
            hidden = hidden + 1
        end
    end
    if hidden > 0 then text(2, mh, (" +%d more reactors "):format(hidden), colors.black, colors.orange) end
end

local function drawDetail(id)
    local entry = reactors[id]
    if not entry or not entry.status then
        selected = nil
        return false
    end
    drawTitle(entry.status.label or ("Reactor #" .. id), true)
    drawSection(id, entry, 2, mh - 1)
    return true
end

local function draw()
    buttons = {}
    win.setVisible(false)
    win.setBackgroundColor(colors.black)
    win.clear()
    if not (selected and drawDetail(selected)) then drawOverview(totals()) end
    win.setVisible(true)
end

local DISPLAY_BASE = "display"
local DISPLAY_SECONDS = 60
local DISPLAY_COMMANDS = { status = true, update = true, reboot = true, name = true, diag = true, view = true }
local displayHandled = {}

local function displayProtocol()
    local group = settings.get("strip.group")
    if type(group) == "string" and group ~= "" then return DISPLAY_BASE .. ":" .. group end
    return DISPLAY_BASE
end

local function displayStatus()
    return { type = "status", kind = "display", program = "display", view = VIEW_KEY, id = os.getComputerID(),
        label = os.getComputerLabel(), version = version }
end

local function displayReply(id, command, ok, message, extra)
    local reply = { type = "result", id = os.getComputerID(), command = command, ok = ok, message = message }
    for k, v in pairs(extra or {}) do reply[k] = v end
    rednet.send(id, reply, displayProtocol())
end

local function diagText()
    local ok, config = pcall(dofile, "/config.lua")
    if not ok or type(config) ~= "table" or type(config.diagText) ~= "function" then return nil end
    return config.diagText("reactordisplay", {
        { "display", function()
            local w, h = monitor.getSize()
            return ("monitor %s, %dx%d chars at scale %s, window %dx%d"):format(peripheral.getName(monitor), w, h, tostring(monitor.getTextScale()), mw, mh)
        end },
        { "devices seen", function()
            local lines = {}
            for _, list in ipairs({ reactors, matrices }) do
                for id, entry in pairs(list) do
                    local status = entry.status or {}
                    lines[#lines + 1] = ("#%s %s v%s %s, last seen %ds ago"):format(tostring(id), tostring(status.label), tostring(status.version), tostring(status.state), math.floor(now() - (entry.seen or 0)))
                end
            end
            table.sort(lines)
            return lines
        end },
    })
end

local function handleDisplay(id, message)
    if type(message) ~= "table" or message.type ~= "command" or type(message.command) ~= "string" then return end
    local target = message.target
    if target ~= nil and target ~= os.getComputerID() and target ~= os.getComputerLabel() then return end
    local command = message.command
    if command == "status" and not message.seq then
        rednet.send(id, displayStatus(), displayProtocol())
        return
    end
    rednet.send(id, { type = "ack", id = os.getComputerID(), command = command, ok = DISPLAY_COMMANDS[command] == true }, displayProtocol())
    if message.seq then
        local key = id .. ":" .. tostring(message.seq)
        if displayHandled[key] then return end
        displayHandled[key] = true
    end
    if command == "status" then
        rednet.send(id, displayStatus(), displayProtocol())
    elseif command == "update" then
        saveData()
        local updated, info = selfUpdate(true)
        if updated then
            displayReply(id, command, true, "updated to v" .. tostring(info) .. ", rebooting")
            sleep(0.5)
            os.reboot()
        end
        if updated == nil then return displayReply(id, command, false, "update failed: " .. tostring(info)) end
        displayReply(id, command, true, "v" .. version .. " is up to date")
    elseif command == "diag" then
        local text = diagText()
        displayReply(id, command, text ~= nil, text and "diagnostics" or "config.lua outdated", { text = text })
    elseif command == "reboot" then
        saveData()
        displayReply(id, command, true, "rebooting")
        sleep(0.5)
        os.reboot()
    elseif command == "view" then
        local value = tostring(message.value or ""):lower()
        if value == "reactor" then value = "fission" end
        if not VIEW_NAMES[value] then return displayReply(id, command, false, "view is turtles, fission or me") end
        if not host then return displayReply(id, command, false, "update the display first") end
        settings.set("display.view", value)
        settings.save()
        displayReply(id, command, true, "showing " .. value)
        if value ~= VIEW_KEY then leaveView = "switch" end
    elseif command == "name" then
        local name = tostring(message.value or "")
        if name == "" then return displayReply(id, command, false, "name expected") end
        os.setComputerLabel(name)
        displayReply(id, command, true, "renamed to " .. name)
        rednet.send(id, displayStatus(), displayProtocol())
    end
end

local function poll()
    rednet.broadcast({ type = "command", command = "status" }, protocol())
    rednet.broadcast({ type = "command", command = "status" }, protocol(FUSION_BASE))
    rednet.broadcast({ type = "command", command = "status" }, protocol(MATRIX_BASE))
end

loadData()
poll()
rednet.broadcast(displayStatus(), displayProtocol())
local tickTimer = os.startTimer(1)
local ticks = 0
local lastUpdateCheck = now()
local tickStarted = os.clock()
draw()
while true do
    local event, a, b, c = os.pullEvent()
    local started = os.clock()
    if event == "rednet_message" and (c == protocol() or c == protocol(FUSION_BASE) or c == protocol(MATRIX_BASE)) then
        remember(a, b)
    elseif event == "rednet_message" and c == displayProtocol() then
        handleDisplay(a, b)
    elseif event == "timer" and a == tickTimer then
        tickTimer = os.startTimer(1)
        tickStarted = os.clock()
        ticks = ticks + 1
        blink = not blink
        recordPower(totals())
        if ticks % DISPLAY_SECONDS == 0 then rednet.broadcast(displayStatus(), displayProtocol()) end
        if ticks % 10 == 0 then poll() end
        if ticks % 60 == 0 then saveData() end
        if now() - lastUpdateCheck > UPDATE_CHECK then
            lastUpdateCheck = now()
            if selfUpdate(false) then
                saveData()
                os.reboot()
            end
        end
        draw()
    elseif event == "monitor_touch" then
        for i = #buttons, 1, -1 do
            local btn = buttons[i]
            if b >= btn.x1 and b <= btn.x2 and c >= btn.y1 and c <= btn.y2 then
                btn.action()
                break
            end
        end
        draw()
    elseif event == "monitor_resize" then
        mw, mh = monitor.getSize()
        win.reposition(1, 1, mw, mh)
        draw()
    elseif event == "key" and a == keys.q then
        saveData()
        win.setVisible(true)
        monitor.setBackgroundColor(colors.black)
        monitor.clear()
        return
    elseif event == "key" and a == keys.u then
        saveData()
        if selfUpdate(true) then os.reboot() end
        draw()
    elseif event == "key" and a == keys.v and host then
        leaveView = "choose"
    elseif event == "key" and a == keys.g then
        term.clear()
        term.setCursorPos(1, 1)
        print("Group (empty = public):")
        write("> ")
        settings.set("strip.group", read() or "")
        settings.save()
        reactors = {}
        matrices = {}
        poll()
        draw()
    end
    if os.clock() > started and os.clock() - tickStarted >= 1 then
        tickTimer = os.startTimer(1)
        tickStarted = os.clock()
    end
    if leaveView then
        saveData()
        host.result = leaveView
        return
    end
end
