local BASE_PROTOCOL = "stripminer"
local REPO = "https://raw.githubusercontent.com/tobfal/cc-stripminer/main/"
local HISTORY_SIZE = 540
local SAMPLE_SECONDS = 20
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
local selected
local buttons = {}

local function remember(id, message)
    if type(message) ~= "table" then return end
    if message.type == "status" then
        local entry = turtles[id] or { history = {} }
        entry.status = message
        entry.seen = now()
        local stats = message.stats or {}
        local last = entry.history[#entry.history]
        if last and ((stats.ores or 0) < last.ores or (stats.moves or 0) < last.moves) then
            entry.history = {}
            last = nil
        end
        if not last or now() - last.t >= SAMPLE_SECONDS then
            entry.history[#entry.history + 1] = {
                t = now(),
                fuel = type(message.fuel) == "number" and message.fuel or 0,
                ores = stats.ores or 0,
                moves = stats.moves or 0,
                z = message.position or 0,
            }
            if #entry.history > HISTORY_SIZE then table.remove(entry.history, 1) end
        end
        turtles[id] = entry
    end
end

local DATA_FILE = "/dashboard.dat"

local function saveData()
    local file = fs.open(DATA_FILE, "w")
    if not file then return end
    file.write(textutils.serialize({ group = settings.get("strip.group"), turtles = turtles }, { compact = true }))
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
    end
end

local function nameOf(id)
    local entry = turtles[id]
    return (entry and entry.status.label) or ("#" .. id)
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

local function text(x, y, value, fg, bg)
    if y < 1 or y > mh or x > mw then return end
    win.setCursorPos(x, y)
    win.setTextColor(fg or colors.white)
    win.setBackgroundColor(bg or colors.black)
    win.write(tostring(value):sub(1, mw - x + 1))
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

local function bar(x, y, w, ratio, color)
    local filled = math.floor(w * ratio + 0.5)
    fill(x, y, w, 1, colors.gray)
    if filled > 0 then fill(x, y, filled, 1, color) end
end

local function age(entry)
    local seconds = math.floor(now() - entry.seen)
    if seconds < 60 then return seconds .. "s" end
    return math.floor(seconds / 60) .. "m"
end

local function worldText(world)
    if type(world) ~= "table" then return "pos unknown" end
    return ("%d %d %d %s"):format(world.x, world.y, world.z, FACINGS[world.facing] or "?")
end

local function blitColor(color)
    return colors.toBlit(color)
end

local function spanText(seconds)
    if seconds < 120 then return math.floor(seconds) .. "s" end
    if seconds < 7200 then return math.floor(seconds / 60) .. "m" end
    return ("%.1fh"):format(seconds / 3600)
end

local function graph(x, y, w, h, history, field, color, title, fromZero)
    fill(x, y, w, h, colors.black)
    if w < 2 or h < 2 then return end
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
    if hi - lo < 10 then
        if fromZero then
            hi = lo + 10
        else
            local mid = (hi + lo) / 2
            lo, hi = mid - 5, mid + 5
        end
    end
    local heights = {}
    local count = #values
    for px = 1, pw do
        local index
        if count >= pw then
            index = px
        elseif count > 0 then
            index = 1 + math.floor((px - 1) * (count - 1) / math.max(1, pw - 1) + 0.5)
        end
        if index then heights[px] = math.max(1, math.floor((values[index] - lo) / (hi - lo) * ph + 0.5)) end
    end
    local on, off = blitColor(color), blitColor(colors.black)
    local gridColor = blitColor(colors.gray)
    for row = 0, rows - 1 do
        local chars, fgs, bgs = {}, {}, {}
        for col = 0, w - 1 do
            local pixels = {}
            for py = 0, 2 do
                local fromBottom = ph - (row * 3 + py)
                for px = 0, 1 do
                    local height = heights[col * 2 + px + 1] or 0
                    pixels[#pixels + 1] = height >= fromBottom
                end
            end
            local invert = pixels[6]
            local code = 128
            local weights = { 1, 2, 4, 8, 16 }
            for i = 1, 5 do
                if pixels[i] ~= invert then code = code + weights[i] end
            end
            local empty = code == 128 and not invert
            local fg, bg = on, off
            if invert then fg, bg = off, on end
            if empty and row % 2 == 1 and col % 4 == 0 then
                chars[#chars + 1] = string.char(140)
                fgs[#fgs + 1] = gridColor
                bgs[#bgs + 1] = off
            else
                chars[#chars + 1] = string.char(code)
                fgs[#fgs + 1] = fg
                bgs[#bgs + 1] = bg
            end
        end
        if plotY + row <= mh then
            win.setCursorPos(x, plotY + row)
            win.blit(table.concat(chars), table.concat(fgs), table.concat(bgs))
        end
    end
    local head = ("%s %d"):format(title, current)
    local range = ("%d..%d"):format(math.floor(lo), math.floor(hi))
    text(x, y, head, colors.white, colors.black)
    if #history >= 2 then
        local seconds = history[#history].t - history[first].t
        local right = range .. "  last " .. spanText(seconds)
        if #head + #right + 2 <= w then text(x + w - #right, y, right, colors.lightGray, colors.black) end
    end
end

local function oreRate(history)
    if #history < 2 then return 0 end
    local first, last = history[1], history[#history]
    local hours = (last.t - first.t) / 3600
    if hours <= 0 then return 0 end
    return math.max(0, math.floor((last.ores - first.ores) / hours + 0.5))
end

local function drawCard(id, x, y, w, h)
    local entry = turtles[id]
    local status = entry.status
    local stats = status.stats or {}
    local phase = tostring(status.phase or "?")
    local stale = now() - entry.seen > 120
    local color = stale and colors.gray or (PHASE_COLORS[phase] or colors.white)
    fill(x, y, w, h, colors.black)
    fill(x, y, w, 1, color)
    text(x + 1, y, nameOf(id), colors.black, color)
    local badge = phase:upper() .. (status.saved and (" (" .. status.saved .. ")") or "")
    text(x + w - #badge - 1, y, badge, colors.black, color)
    local fuelText = tostring(status.fuel)
    text(x + 1, y + 1, "Fuel", colors.lightGray)
    bar(x + 6, y + 1, w - 8 - #fuelText, fuelRatio(status), colors.orange)
    text(x + w - #fuelText - 1, y + 1, fuelText, colors.white)
    text(x + 1, y + 2, worldText(status.world), colors.white)
    text(x + 1, y + 3, ("Ores %d  Scans %d  Unl %d"):format(stats.ores or 0, stats.scans or 0, stats.unloads or 0), colors.white)
    text(x + 1, y + 4, ("Moves %d  %d/h ores"):format(stats.moves or 0, oreRate(entry.history)), colors.white)
    text(x + 1, y + 5, ("v%s  run %dm  seen %s"):format(tostring(status.version), stats.minutes or 0, age(entry)), colors.lightGray)
    if h >= 9 then graph(x + 1, y + 6, w - 2, h - 6, entry.history, "fuel", colors.orange, "Fuel") end
    buttons[#buttons + 1] = { x1 = x, y1 = y, x2 = x + w - 1, y2 = y + h - 1, action = function() selected = id end }
end

local function drawHeader(title)
    fill(1, 1, mw, 1, colors.blue)
    text(2, 1, title, colors.white, colors.blue)
    local group = settings.get("strip.group")
    local right = ("%s  v%s  %s"):format((group and group ~= "") and ("[" .. group .. "]") or "public", version,
        textutils.formatTime(os.time(), true))
    text(mw - #right, 1, right, colors.white, colors.blue)
end

local function sortedIds()
    local ids = {}
    for id in pairs(turtles) do ids[#ids + 1] = id end
    table.sort(ids, function(a, b) return nameOf(a) < nameOf(b) end)
    return ids
end

local function drawOverview()
    drawHeader("Strip Miner Control")
    local ids = sortedIds()
    if #ids == 0 then
        text(2, 3, "Waiting for turtles...", colors.lightGray)
        return
    end
    local columns = math.max(1, math.floor((mw + 1) / 31))
    local cardW = math.floor((mw + 1) / columns) - 1
    local rowsNeeded = math.ceil(#ids / columns)
    local space = mh - 3
    local cardH = math.floor(space / rowsNeeded) - 1
    cardH = math.max(6, math.min(24, cardH))
    local hidden = 0
    for i, id in ipairs(ids) do
        local col = (i - 1) % columns
        local row = math.floor((i - 1) / columns)
        local x = 1 + col * (cardW + 1)
        local y = 3 + row * (cardH + 1)
        if y + cardH - 1 <= mh - 1 then
            drawCard(id, x, y, cardW, cardH)
        else
            hidden = hidden + 1
        end
    end
    if hidden > 0 then text(2, mh - 1, ("+%d more turtles, use a bigger monitor"):format(hidden), colors.orange) end
    local totalOres, mining = 0, 0
    for _, id in ipairs(ids) do
        local status = turtles[id].status
        totalOres = totalOres + ((status.stats or {}).ores or 0)
        if status.phase == "mining" then mining = mining + 1 end
    end
    text(2, 2, ("%d turtles, %d mining, %d ores this session  (tap a card)"):format(#ids, mining, totalOres), colors.lightGray)
end

local function drawDetail(id)
    local entry = turtles[id]
    if not entry then
        selected = nil
        return drawOverview()
    end
    local status = entry.status
    drawHeader(nameOf(id))
    local infoW = math.min(30, math.floor(mw / 3))
    drawCard(id, 1, 3, infoW, 7)
    buttons[#buttons] = nil
    local y = 11
    text(1, y, "Pattern: " .. tostring(status.mode or status.pattern or "?"), colors.lightGray)
    text(1, y + 1, "Chest: " .. tostring(status.chest) .. "  Scanner: " .. tostring(status.scanner), colors.lightGray)
    text(1, y + 2, "Free slots: " .. tostring(status.freeSlots or "?"), colors.lightGray)
    local graphX = infoW + 2
    local graphW = mw - graphX
    local graphH = math.max(4, math.floor((mh - 5) / 3) - 1)
    graph(graphX, 3, graphW, graphH, entry.history, "fuel", colors.orange, "Fuel")
    graph(graphX, 4 + graphH, graphW, graphH, entry.history, "ores", colors.lime, "Ores", true)
    graph(graphX, 5 + 2 * graphH, graphW, graphH, entry.history, "z", colors.lightBlue, "Distance", true)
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

local function poll()
    rednet.broadcast({ type = "command", command = "status" }, protocol())
end

loadData()
poll()
local pollTimer = os.startTimer(5)
local polls = 0
draw()
while true do
    local event, a, b, c = os.pullEvent()
    if event == "rednet_message" and c == protocol() then
        remember(a, b)
        draw()
    elseif event == "timer" and a == pollTimer then
        poll()
        pollTimer = os.startTimer(5)
        polls = polls + 1
        if polls % 12 == 0 then saveData() end
        draw()
    elseif event == "monitor_touch" then
        for i = #buttons, 1, -1 do
            local btn = buttons[i]
            if a and b >= btn.x1 and b <= btn.x2 and c >= btn.y1 and c <= btn.y2 then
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
end
