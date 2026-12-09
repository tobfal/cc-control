local timeOk, timeConfig = pcall(dofile, "/config.lua")
local function localDate(format)
    if timeOk and type(timeConfig) == "table" and type(timeConfig.date) == "function" then return timeConfig.date(format) end
    return os.date("!" .. format, math.floor(os.epoch("local") / 1000))
end
local VIEW_KEY = "me"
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

local BASE_PROTOCOL = "me"
local PREFIX = "medisplay."
local SAMPLE_SECONDS = 20
local HISTORY_SIZE = 360
local OFFLINE_SECONDS = 30
local UPDATE_CHECK = 1800
local DATA_FILE = "/medisplay.dat"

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

local bridges = {}
local selected = settings.get(PREFIX .. "selected")
local buttons = {}
local blink = false

local function saveData()
    local file = fs.open(DATA_FILE, "w")
    if not file then return end
    local history = {}
    for id, entry in pairs(bridges) do history[id] = entry.history end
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
        if type(list) == "table" then bridges[id] = { history = list, seen = 0 } end
    end
end

local function ratio(used, total)
    if type(used) ~= "number" or type(total) ~= "number" or total <= 0 then return nil end
    return used / total
end

local function remember(id, message)
    if type(message) ~= "table" or message.type ~= "status" or message.kind ~= "me" then return end
    local entry = bridges[id]
    if not entry then
        entry = { history = {} }
        bridges[id] = entry
    end
    entry.status = message
    entry.seen = now()
    local last = entry.history[#entry.history]
    if last and now() - last.t < SAMPLE_SECONDS then return end
    local storage = type(message.storage) == "table" and message.storage or {}
    local chest = type(message.chest) == "table" and message.chest or {}
    local imported = tonumber(chest.imported) or 0
    local rate = 0
    if last and last.importedTotal and imported >= last.importedTotal and now() > last.t then
        rate = (imported - last.importedTotal) / (now() - last.t) * 60
    end
    entry.history[#entry.history + 1] = {
        t = now(),
        items = (ratio(storage.itemsUsed, storage.itemsTotal) or 0) * 100,
        energy = (ratio(storage.energy, storage.energyMax) or 0) * 100,
        usage = storage.energyUse or 0,
        importedTotal = imported,
        imported = rate,
    }
    if #entry.history > HISTORY_SIZE then table.remove(entry.history, 1) end
end

local function sortedIds()
    local ids = {}
    for id, entry in pairs(bridges) do
        if entry.status then ids[#ids + 1] = id end
    end
    table.sort(ids)
    return ids
end

local function current()
    local ids = sortedIds()
    if #ids == 0 then return nil end
    for _, id in ipairs(ids) do
        if id == selected then return id end
    end
    return ids[1]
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

local function drawEnergy(status, x, y, w, h)
    local s = type(status.storage) == "table" and status.storage or {}
    panel(x, y, w, "ENERGY", status.online, colors.yellow)
    if not status.online then return end
    local net = (s.energyIn or 0) - (s.energyUse or 0)
    row(x, y + 2, w, "Stored", ("%s / %s AE"):format(short(s.energy), short(s.energyMax)))
    row(x, y + 3, w, "Input", short(s.energyIn) .. " AE/t", colors.lime)
    row(x, y + 4, w, "Usage", short(s.energyUse) .. " AE/t", colors.orange)
    row(x, y + 5, w, "Net", (net >= 0 and "+" or "") .. short(net) .. " AE/t", net >= 0 and colors.lime or colors.red)
    local cpus = s.cpus
    row(x, y + 6, w, "Crafting CPUs", cpus == nil and "?" or (cpus == 0 and "none" or ("%d busy of %d"):format(s.cpusBusy or 0, cpus)), cpus == 0 and colors.orange or colors.white)
    if y + 9 <= y + h then gauge(x, y + 8, w, "Energy", ratio(s.energy, s.energyMax), colors.yellow, (ratio(s.energy, s.energyMax) or 1) < 0.2) end
end

local function drawStorage(status, x, y, w, h)
    local s = type(status.storage) == "table" and status.storage or {}
    panel(x, y, w, "STORAGE", status.online, colors.cyan)
    if not status.online then return end
    row(x, y + 2, w, "Item types", status.types and tostring(status.types) or "?")
    row(x, y + 3, w, "Items stored", short(status.totalItems))
    local gy = y + 5
    local gauges = {
        { "Items", ratio(s.itemsUsed, s.itemsTotal), colors.cyan },
        { "Fluids", ratio(s.fluidsUsed, s.fluidsTotal), colors.blue },
        { "Chemicals", ratio(s.chemUsed, s.chemTotal), colors.purple },
    }
    if type(s.extItemsTotal) == "number" and s.extItemsTotal > 0 then gauges[#gauges + 1] = { "External items", ratio(s.extItemsUsed, s.extItemsTotal), colors.lightBlue } end
    for _, entry in ipairs(gauges) do
        if gy + 1 > y + h then break end
        if entry[2] == nil then
            row(x, gy, w, entry[1], "none", colors.gray)
            gy = gy + 1
        else
            gauge(x, gy, w, entry[1], entry[2], entry[3], entry[2] > 0.9)
            gy = gy + 2
        end
    end
end

local function drawChest(status, x, y, w, h)
    local c = type(status.chest) == "table" and status.chest or {}
    panel(x, y, w, "TURTLE CHEST", c.name ~= nil, c.err and colors.orange or colors.lime)
    if not c.name then
        fill(x, y + 2, w, 1, colors.black)
        text(x, y + 2, clip(c.note or "not connected", w), colors.gray)
        return
    end
    row(x, y + 2, w, "Chest", c.mode == "side" and (c.name .. " of the bridge") or c.name, colors.lightGray)
    row(x, y + 3, w, "Imported", short(c.imported) .. " items")
    row(x, y + 4, w, "Last import", c.ago and (duration(c.ago) .. " ago") or "-")
    row(x, y + 5, w, "Fuel sent", short(c.exported) .. " " .. tostring(c.fuelItem or ""):gsub("^.*:", ""))
    local gy = y + 7
    if c.size then
        gauge(x, gy, w, "Slots used", ratio(c.used, c.size), colors.lime, (ratio(c.used, c.size) or 0) > 0.8)
        gy = gy + 2
    end
    if (c.keep or 0) > 0 then
        gauge(x, gy, w, ("Fuel %s / %s"):format(short(c.fuel), short(c.keep)), ratio(c.fuel, c.keep), colors.brown, (c.fuel or 0) < (c.keep or 0) / 2)
        gy = gy + 2
    end
    local warn = c.err or c.fuelNote
    if warn and gy <= y + h then
        for i, line in ipairs({ clip(warn, w) }) do text(x, gy + i - 1, line, colors.orange) end
    end
end

local function itemList(x, y, w, h, title, list, columns)
    text(x, y, title, colors.white)
    if #list == 0 then
        text(x, y + 1, "none", colors.gray)
        return
    end
    for i = 1, math.min(#list, h - 1) do
        local item = list[i]
        local value, color = columns(item)
        value = tostring(value)
        text(x, y + i, clip(item.display or item.name, w - #value - 1), color or colors.lightGray)
        text(x + w - #value, y + i, value, color or colors.white)
    end
end

local function drawHeader(id, entry, ids)
    local status = entry.status
    local quiet = now() - entry.seen
    local state, color = tostring(status.state or "?"), status.stateColor or colors.white
    if quiet > OFFLINE_SECONDS then state, color = "NO SIGNAL " .. duration(quiet), colors.gray end
    local fg = colors.black
    if color == colors.red and blink then color, fg = colors.black, colors.red end
    fill(1, 1, mw, 1, colors.blue)
    local name = status.label or ("ME #" .. id)
    text(2, 1, name, colors.white, colors.blue)
    local right = ("bridge v%s  display v%s  %s "):format(tostring(status.version or "?"), version, localDate("%H:%M"))
    text(mw - #right + 1, 1, right, colors.lightGray, colors.blue)
    viewButton(mw - #right - 9, 1, colors.blue)
    if #ids > 1 then
        local label = ("< %d/%d >"):format(1, #ids)
        for i, other in ipairs(ids) do
            if other == id then label = ("< %d/%d >"):format(i, #ids) end
        end
        local x = #name + 4
        text(x, 1, label, colors.yellow, colors.blue)
        buttons[#buttons + 1] = { x1 = x, y1 = 1, x2 = x + #label - 1, y2 = 1, action = function()
            for i, other in ipairs(ids) do
                if other == id then
                    selected = ids[i % #ids + 1]
                    settings.set(PREFIX .. "selected", selected)
                    settings.save()
                    return
                end
            end
        end }
    end
    fill(1, 2, mw, 2, color)
    text(2, 2, clip(state, mw - 2), fg, color)
    if status.detail then text(2, 3, clip(status.detail, mw - 2), fg, color) end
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

local function draw()
    buttons = {}
    win.setVisible(false)
    win.setBackgroundColor(colors.black)
    win.clear()
    local id = current()
    if not id then
        text(2, 2, "Waiting for an ME bridge...", colors.lightGray)
        local group = settings.get("strip.group")
        text(2, 4, "Group: " .. ((group and group ~= "") and group or "public"), colors.gray)
        text(2, 5, "Display v" .. version, colors.gray)
        viewButton(2, 7, colors.black)
        win.setVisible(true)
        return
    end
    local entry = bridges[id]
    local status = entry.status
    drawHeader(id, entry, sortedIds())
    local top = 5
    local gap = 2
    local colW = math.floor((mw - 2 - gap * 2) / 3)
    local panelH = math.min(13, math.max(9, math.floor((mh - top) * 0.3)))
    local x2, x3 = 2 + colW + gap, 2 + (colW + gap) * 2
    drawEnergy(status, 2, top, colW, panelH)
    drawStorage(status, x2, top, colW, panelH)
    drawChest(status, x3, top, colW, panelH)
    local gy = top + panelH + 1
    local rest = mh - gy + 1
    local graphH = math.floor(rest / 3)
    if graphH >= 3 then
        graph(2, gy, colW, graphH, entry.history, "items", colors.cyan, "Item storage", "%", 100)
        graph(2, gy + graphH, colW, graphH, entry.history, "energy", colors.yellow, "AE stored", "%", 100)
        graph(2, gy + graphH * 2, colW, graphH, entry.history, "imported", colors.lime, "From turtles", "/min")
    end
    local watched = type(status.items) == "table" and status.items or {}
    local imported = type(status.chest) == "table" and type(status.chest.top) == "table" and status.chest.top or {}
    local watchH = math.max(4, math.min(#watched + 2, rest - math.min(#imported + 2, 12)))
    itemList(x2, gy, colW, watchH, "Watched items", watched, function(item)
        local value = short(item.amount)
        if item.min then value = value .. "/" .. short(item.min) end
        if item.rate then value = value .. (" %s%s/h"):format(item.rate >= 0 and "+" or "", short(math.floor(item.rate + 0.5))) end
        local low = item.min and type(item.amount) == "number" and item.amount < item.min
        return value, low and colors.orange or (item.crafting and colors.yellow or nil)
    end)
    itemList(x2, gy + watchH + 1, colW, rest - watchH - 1, "Imported from turtles (since start)", imported, function(item) return short(item.amount) end)
    local stored = type(status.top) == "table" and status.top or {}
    local topH = math.min(#stored + 2, math.floor(rest / 2))
    itemList(x3, gy, colW, topH, "Most stored", stored, function(item) return short(item.amount) end)
    drawEvents(status, x3, gy + topH + 1, colW, rest - topH - 1)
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
    return config.diagText("medisplay", {
        { "display", function()
            local w, h = monitor.getSize()
            return ("monitor %s, %dx%d chars at scale %s, window %dx%d"):format(peripheral.getName(monitor), w, h, tostring(monitor.getTextScale()), mw, mh)
        end },
        { "devices seen", function()
            local lines = {}
            for id, entry in pairs(bridges) do
                local status = entry.status or {}
                lines[#lines + 1] = ("#%d %s v%s %s, last seen %ds ago"):format(id, tostring(status.label), tostring(status.version), tostring(status.state), math.floor(now() - (entry.seen or 0)))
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
        if type(b) == "table" and b.type == "status" and (current() == a) then draw() end
    elseif event == "rednet_message" and c == displayProtocol() then
        handleDisplay(a, b)
    elseif event == "timer" and a == tickTimer then
        tickTimer = os.startTimer(1)
        tickStarted = os.clock()
        ticks = ticks + 1
        blink = not blink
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
        bridges = {}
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
