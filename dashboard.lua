local timeOk, timeConfig = pcall(dofile, "/config.lua")
local function localDate(format)
    if timeOk and type(timeConfig) == "table" and type(timeConfig.date) == "function" then return timeConfig.date(format) end
    return os.date("!" .. format, math.floor(os.epoch("local") / 1000))
end
local VIEW_KEY = "turtles"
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

local BASE_PROTOCOL = "stripminer"
local HISTORY_SIZE = 540
local SAMPLE_SECONDS = 20
local RATE_SECONDS = 300
local OFFLINE_SECONDS = 180
local LOW_FUEL = 2000
local ORES_REFRESH = 60
local UPDATE_CHECK = 1800
local FACINGS = { [0] = "N", [1] = "E", [2] = "S", [3] = "W" }

local PHASE_COLORS = {
    mining = colors.lime, idle = colors.lightGray, paused = colors.yellow, waiting = colors.orange,
    chest_full = colors.red, returning = colors.cyan, done = colors.blue,
}

local version = "?"
if fs.exists("/config.lua") then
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

if not host and selfUpdate(false) then
    os.reboot()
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

local function protocol()
    local group = settings.get("strip.group")
    if type(group) == "string" and group ~= "" then return BASE_PROTOCOL .. ":" .. group end
    return BASE_PROTOCOL
end

local function now()
    return os.epoch("utc") / 1000
end

monitor.setTextScale(0.5)
local mw, mh = monitor.getSize()
local win = window.create(monitor, 1, 1, mw, mh, false)

local turtles = {}
local events = {}
local MAX_EVENTS = 100
local selected
local buttons = {}
local blink = false

local function localSeconds()
    if timeOk and type(timeConfig) == "table" and type(timeConfig.localSeconds) == "function" then return timeConfig.localSeconds() end
    return math.floor(os.epoch("local") / 1000)
end

local function today()
    return os.date("!%Y-%m-%d", localSeconds())
end

local function nameOf(id)
    local entry = turtles[id]
    return (entry and entry.status and entry.status.label) or ("#" .. id)
end

local function addEvent(id, textValue, color)
    table.insert(events, 1, { t = os.date("!%H:%M", localSeconds()), name = nameOf(id), text = textValue, color = color })
    while #events > MAX_EVENTS do table.remove(events) end
end

local function addTotals(entry, stats)
    local last = entry.lastStats
    local reset = not last or (stats.ores or 0) < (last.ores or 0) or (stats.moves or 0) < (last.moves or 0)
    local base = reset and {} or last
    entry.totals = entry.totals or { ores = 0, moves = 0, scans = 0, unloads = 0, minutes = 0 }
    if entry.dayDate ~= today() then
        entry.dayDate = today()
        entry.day = { ores = 0, moves = 0 }
        entry.minedDay = {}
    end
    entry.minedTotal = entry.minedTotal or {}
    entry.minedDay = entry.minedDay or {}
    local baseMined = (not reset and last.mined) or {}
    local minedCopy = {}
    for name, count in pairs(type(stats.mined) == "table" and stats.mined or {}) do
        minedCopy[name] = count
        local delta = count - (baseMined[name] or 0)
        if delta > 0 then
            entry.minedTotal[name] = (entry.minedTotal[name] or 0) + delta
            entry.minedDay[name] = (entry.minedDay[name] or 0) + delta
        end
    end
    for key in pairs(entry.totals) do
        local delta = (stats[key] or 0) - (base[key] or 0)
        if delta > 0 then
            entry.totals[key] = entry.totals[key] + delta
            if entry.day[key] then entry.day[key] = entry.day[key] + delta end
        end
    end
    entry.lastStats = { ores = stats.ores, moves = stats.moves, scans = stats.scans, unloads = stats.unloads, minutes = stats.minutes, mined = minedCopy }
    entry.days = entry.days or {}
    entry.days[today()] = entry.day.ores
    local dates = {}
    for date in pairs(entry.days) do dates[#dates + 1] = date end
    table.sort(dates)
    for i = 1, #dates - 14 do entry.days[dates[i]] = nil end
end

local stateOf

local function trackState(id)
    local entry = turtles[id]
    local state, color = stateOf(entry)
    if entry.state ~= state then
        if entry.state ~= nil then addEvent(id, state, color) end
        entry.state = state
    end
end

local function remember(id, message)
    if type(message) ~= "table" then return end
    if message.type == "result" and message.command == "ores" then
        local entry = turtles[id]
        if entry and type(message.ores) == "table" then
            entry.ores = message.ores
            entry.oresAt = now()
            if type(message.targets) == "string" then entry.status.targets = message.targets end
        end
        return
    end
    if message.type ~= "status" then return end
    local entry = turtles[id]
    local old = entry and entry.status
    if not entry then
        entry = { history = {} }
        turtles[id] = entry
    end
    entry.status = message
    entry.seen = now()
    if not old then
        addEvent(id, "connected", colors.white)
    else
        if old.version ~= message.version and message.version then
            addEvent(id, "updated to v" .. tostring(message.version), colors.lightBlue)
        end
        if (old.targets or "") ~= (message.targets or "") then
            addEvent(id, "targets " .. ((message.targets or "") == "" and "all ores" or message.targets), colors.lime)
        end
    end
    trackState(id)
    local stats = message.stats
    if type(stats) ~= "table" then return end
    addTotals(entry, stats)
    local last = entry.history[#entry.history]
    if last and ((stats.ores or 0) < last.ores or (stats.moves or 0) < last.moves) then
        entry.history = {}
        last = nil
    end
    if last and now() - last.t < SAMPLE_SECONDS then return end
    local sample = {
        t = now(),
        fuel = type(message.fuel) == "number" and message.fuel or 0,
        ores = stats.ores or 0,
        moves = stats.moves or 0,
        z = message.position or 0,
        y = type(message.world) == "table" and message.world.y or 0,
        rate = 0,
    }
    local base
    for i = #entry.history, 1, -1 do
        base = entry.history[i]
        if sample.t - base.t >= RATE_SECONDS then break end
    end
    if base and sample.t > base.t then
        sample.rate = (sample.ores - base.ores) / ((sample.t - base.t) / 60)
    end
    entry.history[#entry.history + 1] = sample
    if #entry.history > HISTORY_SIZE then table.remove(entry.history, 1) end
end

local DATA_FILE = "/dashboard.dat"

local function saveData()
    local file = fs.open(DATA_FILE, "w")
    if not file then return end
    file.write(textutils.serialize({ group = settings.get("strip.group"), turtles = turtles, events = events }, { compact = true }))
    file.close()
end

local function loadData()
    if not fs.exists(DATA_FILE) then return end
    local file = fs.open(DATA_FILE, "r")
    if not file then return end
    local data = textutils.unserialize(file.readAll())
    file.close()
    if type(data) == "table" and data.group == settings.get("strip.group") and type(data.turtles) == "table" then
        turtles = data.turtles
        if type(data.events) == "table" then events = data.events end
        for _, entry in pairs(turtles) do entry.oresAsked = nil end
    end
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

local function button(x, y, label, color, action)
    local width = #label + 2
    fill(x, y, width, 1, color)
    text(x + 1, y, label, colors.black, color)
    buttons[#buttons + 1] = { x1 = x, y1 = y, x2 = x + width - 1, y2 = y, action = action }
    return x + width + 1
end

local function fuelRatio(status)
    local fuel = status.fuel
    if type(fuel) ~= "number" then return 1 end
    local limit = type(status.fuelLimit) == "number" and status.fuelLimit > 0 and status.fuelLimit or 100000
    return math.min(1, fuel / limit)
end

local function bar(x, y, w, ratio, color, back)
    if w <= 0 then return end
    local filled = math.floor(w * ratio + 0.5)
    fill(x, y, w, 1, back or colors.gray)
    if filled > 0 then fill(x, y, filled, 1, color) end
end

local function duration(seconds)
    seconds = math.max(0, math.floor(seconds))
    if seconds < 60 then return seconds .. "s" end
    if seconds < 3600 then return math.floor(seconds / 60) .. "m" end
    return ("%dh%02dm"):format(math.floor(seconds / 3600), math.floor(seconds % 3600 / 60))
end

local function worldText(world)
    if type(world) ~= "table" then return "position unknown" end
    return ("X %d  Y %d  Z %d  %s"):format(world.x, world.y, world.z, FACINGS[world.facing] or "?")
end

local function oreRate(entry)
    local last = entry.history[#entry.history]
    if not last or entry.status.phase ~= "mining" then return 0 end
    return last.rate or 0
end

local function alertOf(entry)
    local status = entry.status
    local quiet = now() - entry.seen
    if quiet > OFFLINE_SECONDS then return "NO SIGNAL " .. duration(quiet), colors.gray end
    if status.phase == "chest_full" then return "CHEST FULL", colors.red end
    if status.phase == "waiting" then return "OUT OF FUEL", colors.orange end
    if type(status.fuel) == "number" and status.fuel < LOW_FUEL and status.phase ~= "idle" then
        return "LOW FUEL", colors.yellow
    end
    if status.chest == false then return "NO CHEST", colors.red end
    return nil
end

stateOf = function(entry)
    local alert, color = alertOf(entry)
    if alert then
        if alert:find("^NO SIGNAL") then return "no signal", colors.gray end
        return alert:lower(), color
    end
    local phase = tostring(entry.status.phase or "?")
    return phase:gsub("_", " "), PHASE_COLORS[phase] or colors.white
end

local function fuelLeft(entry)
    local history = entry.history
    if type(entry.status.fuel) ~= "number" or #history < 2 then return nil end
    local lastT = history[#history].t
    local burn, gain, startT = 0, 0, nil
    for i = #history, 2, -1 do
        local a, b = history[i - 1], history[i]
        if lastT - a.t > 1800 then break end
        local delta = b.fuel - a.fuel
        if delta < 0 then burn = burn - delta else gain = gain + delta end
        startT = a.t
    end
    if not startT or lastT - startT < 300 then return nil end
    local perHour = (burn - gain) / ((lastT - startT) / 3600)
    if perHour <= 0 then return math.huge, perHour end
    return entry.status.fuel / perHour, perHour
end

local function fuelLeftText(entry)
    local hours = fuelLeft(entry)
    if not hours then return nil end
    if hours == math.huge then return "stable", colors.lime end
    local color = hours < 1 and colors.red or (hours < 3 and colors.yellow or colors.lightGray)
    if hours >= 99 then return ">99h", colors.lightGray end
    if hours < 1 then return ("~%dm"):format(math.floor(hours * 60)), color end
    return ("~%.1fh"):format(hours), color
end

local function dayOres(entry)
    if entry.dayDate ~= today() or not entry.day then return 0 end
    return entry.day.ores or 0
end

local function targetsText(status)
    local value = status.targets
    if type(value) ~= "string" or value == "" then return "all ores", colors.lightGray end
    return value:gsub(",", ", "), colors.lime
end

local function blitColor(color)
    return colors.toBlit(color)
end

local function number(value)
    if value == math.floor(value) or math.abs(value) >= 100 then return ("%d"):format(math.floor(value + 0.5)) end
    return ("%.1f"):format(value)
end

local function graph(x, y, w, h, history, field, color, title, fromZero)
    fill(x, y, w, h, colors.black)
    if w < 2 or h < 2 then return end
    if #history == 0 then
        text(x, y, title, colors.white, colors.black)
        text(x, y + 1, "no data yet", colors.gray, colors.black)
        return
    end
    local plotY, rows = y + 1, h - 1
    local pw, ph = w * 2, rows * 3
    local first = math.max(1, #history - pw + 1)
    local values = {}
    for i = first, #history do values[#values + 1] = history[i][field] or 0 end
    local current = values[#values] or 0
    local lo, hi = math.huge, -math.huge
    for _, value in ipairs(values) do
        lo = math.min(lo, value)
        hi = math.max(hi, value)
    end
    if #values == 0 then lo, hi = 0, 0 end
    if fromZero then lo = math.min(lo, 0) end
    local minSpan = fromZero == "rate" and 1 or 10
    if hi - lo < minSpan then
        if fromZero then
            hi = lo + minSpan
        else
            local mid = (hi + lo) / 2
            lo, hi = mid - minSpan / 2, mid + minSpan / 2
        end
    end
    local heights = {}
    local offset = pw - #values
    for i, value in ipairs(values) do
        heights[offset + i] = math.max(1, math.floor((value - lo) / (hi - lo) * ph + 0.5))
    end
    local on, off = blitColor(color), blitColor(colors.black)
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
    local head = ("%s %s"):format(title, number(current))
    text(x, y, head, colors.white, colors.black)
    if #history >= 2 then
        local right = number(lo) .. ".." .. number(hi) .. "  last " .. duration(history[#history].t - history[first].t)
        if #head + #right + 2 <= w then text(x + w - #right, y, right, colors.lightGray, colors.black) end
    end
end

local function cardHeader(id, x, y, w)
    local entry = turtles[id]
    local status = entry.status
    local phase = tostring(status.phase or "?")
    local alert, alertColor = alertOf(entry)
    local color = alertColor or PHASE_COLORS[phase] or colors.white
    local label = alert or (phase:upper():gsub("_", " ") .. (status.saved and (" (" .. status.saved .. ")") or ""))
    local fg = colors.black
    if alert and alertColor ~= colors.gray and blink then
        color, fg = colors.black, alertColor
    end
    fill(x, y, w, 1, color)
    text(x + 1, y, clip(nameOf(id), w - #label - 3), fg, color)
    text(x + w - #label - 1, y, label, fg, color)
end

local function fuelLine(entry, x, y, w)
    local status = entry.status
    local fuelText = tostring(status.fuel)
    local leftText, leftColor = fuelLeftText(entry)
    local right = fuelText .. (leftText and (" " .. leftText) or "")
    text(x, y, "Fuel", colors.lightGray)
    local barColor = (type(status.fuel) == "number" and status.fuel < LOW_FUEL) and colors.red or colors.orange
    bar(x + 5, y, w - 6 - #right, fuelRatio(status), barColor)
    text(x + w - #right, y, fuelText, colors.white)
    if leftText then text(x + w - #leftText, y, leftText, leftColor) end
end

local function drawCard(id, x, y, w, h)
    local entry = turtles[id]
    local status = entry.status
    local stats = status.stats or {}
    fill(x, y, w, h, colors.black)
    cardHeader(id, x, y, w)
    local targets, targetColor = targetsText(status)
    text(x + 1, y + 1, "Targets", colors.lightGray)
    text(x + 9, y + 1, clip(targets, w - 10), targetColor)
    text(x + 1, y + 2, clip(worldText(status.world), w - 2), colors.white)
    fuelLine(entry, x + 1, y + 3, w - 2)
    local rate = oreRate(entry)
    text(x + 1, y + 4, ("Ores %d"):format(stats.ores or 0), colors.white)
    local rateText = ("%.1f/min"):format(rate)
    text(x + w - #rateText - 1, y + 4, rateText, rate > 0 and colors.lime or colors.lightGray)
    text(x + 1, y + 5, clip(("Today %d  Total %d ores"):format(dayOres(entry), (entry.totals or {}).ores or 0), w - 2), colors.lightGray)
    local footer = ("v%s  run %s  seen %s"):format(tostring(status.version), duration((stats.minutes or 0) * 60), duration(now() - entry.seen))
    text(x + 1, y + 6, clip(footer, w - 2), colors.gray)
    local free = h - 8
    if free >= 8 then
        local half = math.floor(free / 2)
        graph(x + 1, y + 8, w - 2, half, entry.history, "rate", colors.lime, "Ores/min", "rate")
        graph(x + 1, y + 8 + half, w - 2, free - half, entry.history, "fuel", colors.orange, "Fuel")
    elseif free >= 3 then
        graph(x + 1, y + 8, w - 2, free, entry.history, "rate", colors.lime, "Ores/min", "rate")
    end
    buttons[#buttons + 1] = { x1 = x, y1 = y, x2 = x + w - 1, y2 = y + h - 1, action = function() selected = id end }
end

local function drawHeader(title)
    fill(1, 1, mw, 1, colors.blue)
    text(2, 1, title, colors.white, colors.blue)
    local group = settings.get("strip.group")
    local right = ("%s  v%s  %s"):format((group and group ~= "") and ("[" .. group .. "]") or "public", version,
        textutils.formatTime(os.time(), true))
    text(mw - #right, 1, right, colors.white, colors.blue)
    viewButton(mw - #right - 10, 1, colors.blue)
end

local function sortedIds()
    local ids = {}
    for id in pairs(turtles) do ids[#ids + 1] = id end
    table.sort(ids, function(a, b) return nameOf(a) < nameOf(b) end)
    return ids
end

local function drawSummary(ids)
    fill(1, 2, mw, 1, colors.gray)
    local counts, order = {}, {}
    local totalRate, totalOres = 0, 0
    for _, id in ipairs(ids) do
        local entry = turtles[id]
        local alert, color = alertOf(entry)
        local key = alert and alert:match("^(%u+ ?%u*)") or tostring(entry.status.phase or "?"):gsub("_", " ")
        if alert and alert:find("^NO SIGNAL") then key = "NO SIGNAL" end
        key = key:lower()
        if not counts[key] then
            counts[key] = { n = 0, color = color or PHASE_COLORS[entry.status.phase] or colors.white }
            order[#order + 1] = key
        end
        counts[key].n = counts[key].n + 1
        totalRate = totalRate + oreRate(entry)
        totalOres = totalOres + dayOres(entry)
    end
    local x = 2
    text(x, 2, ("%d turtles"):format(#ids), colors.white, colors.gray)
    x = x + #tostring(#ids) + 10
    for _, key in ipairs(order) do
        local label = (" %d %s "):format(counts[key].n, key)
        if x + #label > mw - 30 then break end
        text(x, 2, label, colors.black, counts[key].color)
        x = x + #label + 1
    end
    local right = ("%.1f ores/min  %d today"):format(totalRate, totalOres)
    text(mw - #right, 2, right, colors.white, colors.gray)
end

local function drawOverview()
    drawHeader("Strip Miner Control")
    local ids = sortedIds()
    if #ids == 0 then
        text(2, 3, "Waiting for turtles...", colors.lightGray)
        return
    end
    drawSummary(ids)
    local columns = math.max(1, math.min(#ids, math.floor((mw + 1) / 31)))
    local cardW = math.floor((mw + 1) / columns) - 1
    local rowsNeeded = math.ceil(#ids / columns)
    local cardH = math.floor((mh - 4) / rowsNeeded) - 1
    cardH = math.max(7, math.min(30, cardH))
    local hidden = 0
    for i, id in ipairs(ids) do
        local col = (i - 1) % columns
        local row = math.floor((i - 1) / columns)
        local x = 1 + col * (cardW + 1)
        local y = 4 + row * (cardH + 1)
        if y + cardH - 1 <= mh - 1 then
            drawCard(id, x, y, cardW, cardH)
        else
            hidden = hidden + 1
        end
    end
    local tx = 1
    fill(1, mh, mw, 1, colors.gray)
    if hidden > 0 then
        local note = ("+%d more turtles "):format(hidden)
        text(tx, mh, note, colors.black, colors.orange)
        tx = tx + #note + 1
    end
    for _, event in ipairs(events) do
        local part = ("%s %s %s"):format(event.t, event.name, event.text)
        if tx + #part > mw then break end
        text(tx, mh, event.t .. " ", colors.lightGray, colors.gray)
        text(tx + #event.t + 1, mh, event.name .. " ", colors.white, colors.gray)
        text(tx + #event.t + #event.name + 2, mh, event.text, event.color or colors.white, colors.gray)
        tx = tx + #part + 3
        if tx <= mw then text(tx - 2, mh, "|", colors.black, colors.gray) end
    end
end

local function drawOres(entry, x, y, w, h)
    text(x, y, "Ores seen in scans", colors.white)
    if h < 2 then return end
    local ores = entry.ores
    if type(ores) ~= "table" then
        text(x, y + 1, "asking the turtle...", colors.gray)
        text(x, y + 2, "(mining: at next check-in)", colors.gray)
        return
    end
    local list, total = {}, 0
    for name, count in pairs(ores) do
        list[#list + 1] = { name = name, count = count }
        total = total + count
    end
    if #list == 0 then
        text(x, y + 1, "no scans yet", colors.gray)
        return
    end
    table.sort(list, function(a, b) return a.count > b.count end)
    local targets = {}
    for name in tostring(entry.status.targets or ""):gmatch("[^,%s]+") do targets[name] = true end
    local nameW = math.min(14, math.floor(w / 3))
    local max = list[1].count
    local rows = math.min(#list, h - 1)
    for i = 1, rows do
        local item = list[i]
        local row = y + i
        local color = targets[item.name] and colors.lime or colors.lightBlue
        local share = ("%d%%"):format(math.floor(item.count / total * 100 + 0.5))
        text(x, row, clip(item.name, nameW), targets[item.name] and colors.lime or colors.white)
        local barW = w - nameW - #share - 2
        bar(x + nameW + 1, row, barW, item.count / max, color, colors.black)
        text(x + w - #share, row, share, colors.lightGray)
    end
    if #list > rows then text(x, y + h, ("+%d more"):format(#list - rows), colors.gray) end
end

local function drawMined(entry, x, y, w, h)
    text(x, y, "Mined", colors.white)
    local note = "today/total"
    text(x + w - #note, y, note, colors.gray)
    if h < 2 then return end
    local total = entry.minedTotal or {}
    local day = (entry.dayDate == today() and entry.minedDay) or {}
    local list = {}
    for name, count in pairs(total) do list[#list + 1] = { name = name, count = count } end
    if #list == 0 then
        text(x, y + 1, "nothing unloaded yet", colors.gray)
        return
    end
    table.sort(list, function(a, b) return a.count > b.count end)
    local targets = {}
    for name in tostring(entry.status.targets or ""):gmatch("[^,%s]+") do targets[name] = true end
    local nameW = math.min(14, math.floor(w / 3))
    local rows = math.min(#list, h - 1)
    for i = 1, rows do
        local item = list[i]
        local row = y + i
        local numbers = ("%d/%d"):format(day[item.name] or 0, item.count)
        local isTarget = targets[item.name]
        text(x, row, clip(item.name, nameW), isTarget and colors.lime or colors.white)
        bar(x + nameW + 1, row, w - nameW - #numbers - 2, item.count / list[1].count, isTarget and colors.lime or colors.cyan, colors.black)
        text(x + w - #numbers, row, numbers, colors.lightGray)
    end
end

local function drawDays(entry, x, y, w, h)
    fill(x, y, w, h, colors.black)
    text(x, y, "Ores per day", colors.white)
    if h < 4 then return end
    local days = entry.days or {}
    local list, max = {}, 1
    local seconds = localSeconds()
    for i = 6, 0, -1 do
        local date = os.date("!%Y-%m-%d", seconds - i * 86400)
        local count = days[date] or 0
        list[#list + 1] = { label = date:sub(6), count = count, today = i == 0 }
        max = math.max(max, count)
    end
    local colW = math.max(4, math.floor(w / #list))
    local barRows = h - 3
    for i, item in ipairs(list) do
        local cx = x + (i - 1) * colW
        local height = math.floor(item.count / max * barRows + 0.5)
        if item.count > 0 then height = math.max(1, height) end
        fill(cx, y + 2 + barRows - height, colW - 1, height, item.today and colors.lime or colors.lightBlue)
        local value = tostring(item.count)
        if #value <= colW - 1 then text(cx, y + 1 + barRows - height, value, colors.lightGray) end
        text(cx, y + h - 1, item.label:sub(1, colW - 1), item.today and colors.white or colors.gray)
    end
end

local function drawDetail(id)
    local entry = turtles[id]
    if not entry then
        selected = nil
        return drawOverview()
    end
    local status = entry.status
    local stats = status.stats or {}
    drawHeader(nameOf(id))
    local infoW = math.max(30, math.min(44, math.floor(mw * 0.4)))
    cardHeader(id, 1, 3, infoW)
    local lines = {}
    local function line(label, value, color)
        lines[#lines + 1] = { label, value, color }
    end
    local targets, targetColor = targetsText(status)
    line("Targets", targets, targetColor)
    line("Position", worldText(status.world))
    line("Ores", ("%d  (%.1f/min)"):format(stats.ores or 0, oreRate(entry)))
    local totals = entry.totals or {}
    line("Today", ("%d ores  %d moves"):format(dayOres(entry), (entry.dayDate == today() and entry.day and entry.day.moves) or 0))
    line("Total", ("%d ores  %s mined"):format(totals.ores or 0, duration((totals.minutes or 0) * 60)))
    line("Scans", ("%d   Unloads %d"):format(stats.scans or 0, stats.unloads or 0))
    line("Moves", ("%d   Distance %d"):format(stats.moves or 0, status.position or 0))
    local leftText = fuelLeftText(entry)
    local _, perHour = fuelLeft(entry)
    line("Fuel left", leftText and (leftText .. (perHour and perHour > 0 and ("  (-%d/h)"):format(perHour) or "")) or "measuring...")
    line("Fuel taken", tostring(stats.fuelTaken or 0))
    line("Run time", duration((stats.minutes or 0) * 60))
    line("Last seen", duration(now() - entry.seen) .. " ago")
    line("Pattern", tostring(status.mode or status.pattern or "?"))
    line("Equipment", ("chest %s  scanner %s"):format(status.chest and "yes" or "NO", status.scanner and "yes" or "no"),
        status.chest == false and colors.red or nil)
    line("Free slots", tostring(status.freeSlots or "?"))
    line("Version", tostring(status.version))
    for i, item in ipairs(lines) do
        text(2, 3 + i, item[1], colors.lightGray)
        text(13, 3 + i, clip(item[2], infoW - 13), item[3] or colors.white)
    end
    local fuelY = 4 + #lines
    fuelLine(entry, 2, fuelY, infoW - 2)
    local panelY = fuelY + 2
    local room = mh - panelY
    if room >= 12 then
        local minedRows = math.ceil(room / 2)
        drawMined(entry, 2, panelY, infoW - 2, minedRows - 1)
        drawOres(entry, 2, panelY + minedRows, infoW - 2, room - minedRows)
    else
        drawMined(entry, 2, panelY, infoW - 2, room)
    end
    local graphX = infoW + 2
    local graphW = mw - graphX
    local count = mh - 3 >= 4 * 6 and 4 or 3
    local graphH = math.floor((mh - 2) / count) - 1
    local gy = 3
    graph(graphX, gy, graphW, graphH, entry.history, "rate", colors.lime, "Ores/min", "rate")
    gy = gy + graphH + 1
    graph(graphX, gy, graphW, graphH, entry.history, "fuel", colors.orange, "Fuel")
    gy = gy + graphH + 1
    graph(graphX, gy, graphW, graphH, entry.history, "z", colors.lightBlue, "Distance", true)
    if count == 4 then
        gy = gy + graphH + 1
        drawDays(entry, graphX, gy, graphW, graphH)
    end
    button(mw - 7, 2, "Back", colors.lightGray, function() selected = nil end)
end

local function draw()
    buttons = {}
    win.setVisible(false)
    win.setBackgroundColor(colors.black)
    win.clear()
    if selected then drawDetail(selected) else drawOverview() end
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
    return config.diagText("dashboard", {
        { "display", function()
            local w, h = monitor.getSize()
            return ("monitor %s, %dx%d chars at scale %s, window %dx%d"):format(peripheral.getName(monitor), w, h, tostring(monitor.getTextScale()), mw, mh)
        end },
        { "devices seen", function()
            local lines = {}
            for id, entry in pairs(turtles) do
                local status = entry.status or {}
                lines[#lines + 1] = ("#%d %s v%s %s, last seen %ds ago"):format(id, tostring(status.label), tostring(status.version), tostring(status.phase), math.floor(now() - (entry.seen or 0)))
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
end

local function askOres(id)
    local entry = turtles[id]
    if not entry then return end
    if entry.oresAt and now() - entry.oresAt < ORES_REFRESH then return end
    if entry.oresAsked and now() - entry.oresAsked < 5 then return end
    entry.oresAsked = now()
    rednet.send(id, { type = "command", command = "ores", target = id, seq = math.random(1, 2 ^ 30) }, protocol())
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
    if event == "rednet_message" and c == protocol() then
        remember(a, b)
    elseif event == "rednet_message" and c == displayProtocol() then
        handleDisplay(a, b)
    elseif event == "timer" and a == tickTimer then
        tickTimer = os.startTimer(1)
        tickStarted = os.clock()
        ticks = ticks + 1
        blink = not blink
        if ticks % DISPLAY_SECONDS == 0 then rednet.broadcast(displayStatus(), displayProtocol()) end
        if ticks % 5 == 0 then poll() end
        if selected then askOres(selected) end
        for id in pairs(turtles) do trackState(id) end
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
        if selected then askOres(selected) end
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
        turtles = {}
        saveData()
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
