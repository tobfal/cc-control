local BASE_PROTOCOL = "stripminer"

local function groupProtocol()
    local group = settings.get("strip.group")
    if type(group) == "string" and group ~= "" then return BASE_PROTOCOL .. ":" .. group end
    return BASE_PROTOCOL
end

local PROTOCOL = groupProtocol()
local REPO = "https://raw.githubusercontent.com/tobfal/cc-stripminer/main/"
local FACINGS = { [0] = "N", [1] = "E", [2] = "S", [3] = "W" }

local version = "?"
if fs.exists("/config.lua") then
    local ok, config = pcall(dofile, "/config.lua")
    if ok and type(config) == "table" then version = tostring(config.version) end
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

local w, h = term.getSize()
local isColor = term.isColor()
local accentBg = isColor and colors.blue or colors.white
local accentFg = isColor and colors.white or colors.black
local turtles = {}

local function clear()
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
end

local function writeAt(x, y, text, fg, bg)
    term.setCursorPos(x, y)
    term.setTextColor(fg or colors.white)
    term.setBackgroundColor(bg or colors.black)
    term.write(text:sub(1, w - x + 1))
end

local function header(text)
    term.setCursorPos(1, 1)
    term.setBackgroundColor(accentBg)
    term.clearLine()
    writeAt(1, 1, text, accentFg, accentBg)
end

local function remember(id, message)
    if type(message) == "table" and message.type == "status" then
        turtles[id] = { status = message, seen = os.clock() }
    end
end

local function listen(seconds, handler)
    local timer = os.startTimer(seconds)
    while true do
        local event, a, b, c = os.pullEvent()
        if event == "timer" and a == timer then return nil end
        if event == "rednet_message" and c == PROTOCOL then
            remember(a, b)
            if handler and handler(a, b) then return true end
        elseif event == "key" and a == keys.backspace then
            return "cancel"
        end
    end
end

local function refresh()
    rednet.broadcast({ type = "command", command = "status" }, PROTOCOL)
    listen(1.5)
end

local function nameOf(id)
    local entry = turtles[id]
    local label = entry and entry.status.label
    return label or ("#" .. id)
end

local function worldText(world)
    if type(world) ~= "table" then return "pos unknown" end
    return ("%d %d %d %s"):format(world.x, world.y, world.z, FACINGS[world.facing] or "?")
end

local function ageText(entry)
    if not entry then return "" end
    local age = math.floor(os.clock() - entry.seen)
    if age < 60 then return "" end
    return (" %dm old"):format(math.floor(age / 60))
end

local function summary(status)
    local phase = status.phase or "?"
    if status.saved then phase = phase .. "/" .. status.saved end
    return ("%s f%s"):format(phase, tostring(status.fuel))
end

local ALWAYS_WAIT = { log = true, ores = true }
local LONG_COMMANDS = { log = 30, move = 120, gotoy = 300, update = 30, unload = 30 }

local function send(id, command, extra)
    local message = { type = "command", command = command, target = id, seq = math.random(1, 2 ^ 30) }
    for k, v in pairs(extra or {}) do message[k] = v end
    clear()
    header("Sending " .. command)
    writeAt(1, 3, "Waiting for " .. nameOf(id))
    writeAt(1, 4, "Mining turtles answer at")
    writeAt(1, 5, "their next check-in.")
    writeAt(1, 7, "Backspace cancels.")
    local ack
    local deadline = os.clock() + 180
    while os.clock() < deadline and not ack do
        rednet.send(id, message, PROTOCOL)
        local result = listen(0.5, function(sender, reply)
            if sender == id and type(reply) == "table" and reply.type == "ack" and reply.command == command then
                ack = reply
                return true
            end
        end)
        if result == "cancel" then return false, "cancelled" end
    end
    if not ack then return false, "no answer" end
    if ack.ok == false then
        if turtles[id] and turtles[id].status.phase ~= "idle" then
            return false, command .. " is not possible while mining, stop it first"
        end
        return false, "turtle does not know " .. command
    end
    if turtles[id] and turtles[id].status.phase ~= "idle" and not ALWAYS_WAIT[command] then
        return true, "received, the turtle acts on it now"
    end
    local found
    listen(LONG_COMMANDS[command] or 8, function(sender, reply)
        if sender ~= id or type(reply) ~= "table" then return false end
        if reply.type == "result" and reply.command == command then
            found = reply
            return true
        end
        if command == "status" and reply.type == "status" then
            found = { ok = true, message = "status updated" }
            return true
        end
    end)
    if found then return found.ok, found.message, found end
    return true, "received"
end

local function notify(text)
    clear()
    header("Result")
    local y = 3
    local line = ""
    for word in tostring(text):gmatch("%S+") do
        if #line + #word + 1 > w then
            writeAt(1, y, line)
            y = y + 1
            line = word
        else
            line = line == "" and word or (line .. " " .. word)
        end
    end
    writeAt(1, y, line)
    writeAt(1, h, "Press any key")
    os.pullEvent("key")
end

local function ask(prompt)
    clear()
    header(prompt)
    term.setCursorPos(1, 3)
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    write("> ")
    return read()
end

local function choose(title, options, info, hint, onTick)
    local selected = 1
    local timer = onTick and os.startTimer(3)
    while true do
        clear()
        header(title)
        local y = 2
        local lines = type(info) == "function" and info() or info or {}
        for _, line in ipairs(lines) do
            writeAt(1, y, line, colors.lightGray)
            y = y + 1
        end
        local rows = h - y
        local offset = math.max(0, math.min(selected - rows, #options - rows))
        for i = offset + 1, math.min(#options, offset + rows) do
            local row = y + i - offset - 1
            if i == selected then
                term.setCursorPos(1, row)
                term.setBackgroundColor(accentBg)
                term.clearLine()
                writeAt(1, row, "> " .. options[i], accentFg, accentBg)
            else
                writeAt(1, row, "  " .. options[i])
            end
        end
        writeAt(1, h, hint or "Enter ok  Bksp back", colors.lightGray)
        local event, a, b, c = os.pullEvent()
        if event == "key" then
            if a == keys.up then
                selected = selected == 1 and #options or selected - 1
            elseif a == keys.down then
                selected = selected % #options + 1
            elseif a == keys.enter or a == keys.numPadEnter then
                return selected
            elseif a == keys.backspace then
                return nil
            end
        elseif event == "rednet_message" and c == PROTOCOL then
            remember(a, b)
        elseif event == "timer" and a == timer then
            onTick()
            timer = os.startTimer(3)
        end
    end
end

local function parseValue(text)
    if text == "true" or text == "on" then return true end
    if text == "false" or text == "off" then return false end
    return tonumber(text) or text
end

local SETTINGS = {
    { key = "pattern", label = "pattern (line/strip)" },
    { key = "geoLength", label = "line length (0=endless)" },
    { key = "branches", label = "branches (0=endless)" },
    { key = "length", label = "branch length" },
    { key = "spacing", label = "spacing" },
    { key = "dropTrash", label = "drop trash (on/off)" },
    { key = "veinMine", label = "vein mining (on/off)" },
    { key = "geoScan", label = "geo scanner (on/off)" },
    { key = "fuelFromChest", label = "fuel from chest" },
    { key = "yRange", label = "max Y offset" },
    { key = "refuelTarget", label = "refuel to" },
    { key = "minFuel", label = "min fuel" },
    { key = "commInterval", label = "check-in every N moves" },
    { key = "targets", label = "target ores", picker = true },
    { key = "group", label = "group (password)" },
}

local function loadConfig()
    local ok, config = pcall(dofile, "/config.lua")
    if ok and type(config) == "table" and config.pickOres then return config end
    return nil
end

local function orePicker(id)
    local config = loadConfig()
    if not config then return notify("Update the remote first (U).") end
    local ok, result, data = send(id, "ores")
    if not ok or type(data) ~= "table" then return notify("Failed: " .. tostring(result)) end
    local selected = config.pickOres(config.targetSet(data.targets) or {}, data.ores, function(event, a, b, c)
        if event == "rednet_message" and c == PROTOCOL then remember(a, b) end
    end)
    if not selected then return end
    local sent, answer = send(id, "set", { key = "targets", value = config.targetText(selected) })
    notify((sent and "OK: " or "Failed: ") .. tostring(answer))
end

local function settingsMenu(id)
    local options = {}
    for _, entry in ipairs(SETTINGS) do options[#options + 1] = entry.label end
    local choice = choose("Setting", options)
    if not choice then return end
    local entry = SETTINGS[choice]
    if entry.picker then return orePicker(id) end
    local text = ask(entry.label)
    if not text or text == "" then return end
    local ok, result = send(id, "set", { key = entry.key, value = parseValue(text) })
    notify((ok and "OK: " or "Failed: ") .. tostring(result))
end

local MOVE_DIRS = { u = "up", d = "down", f = "forward", b = "back", l = "left", r = "right" }

local function moveMenu(id)
    local dirText = ask("Dir u/d/f/b/l/r")
    local dir = dirText and MOVE_DIRS[dirText:lower():sub(1, 1)]
    if not dir then return notify("Unknown direction.") end
    local count = tonumber(ask("Count")) or 1
    local ok, result = send(id, "move", { dir = dir, count = count })
    notify((ok and "OK: " or "Failed: ") .. tostring(result))
end

local function setPosition(id)
    local x = tonumber(ask("X (F3)"))
    local y = tonumber(ask("Y (F3)"))
    local z = tonumber(ask("Z (F3)"))
    local facing = ask("Facing n/e/s/w")
    if not (x and y and z and facing and facing ~= "") then return notify("Invalid input.") end
    local ok, result = send(id, "setpos", { x = x, y = y, z = z, facing = facing })
    notify((ok and "OK: " or "Failed: ") .. tostring(result))
end

local function startMining(id)
    local status = turtles[id] and turtles[id].status or {}
    local extra = {}
    if status.saved then
        local choice = choose("Saved run exists", { "Resume it", "Start new run", "Cancel" })
        if choice == 1 then
            local ok, result = send(id, "resume")
            return notify((ok and "OK: " or "Failed: ") .. tostring(result))
        elseif choice ~= 2 then
            return
        end
        extra.force = true
    end
    local ok, result = send(id, "start", extra)
    if not ok and tostring(result):find("saved run") then
        local choice = choose("Saved run exists", { "Resume it", "Start new run", "Cancel" })
        if choice == 1 then
            ok, result = send(id, "resume")
        elseif choice == 2 then
            ok, result = send(id, "start", { force = true })
        else
            return
        end
    end
    notify((ok and "OK: " or "Failed: ") .. tostring(result))
end

local function simple(id, command)
    local ok, result = send(id, command)
    notify((ok and "OK: " or "Failed: ") .. tostring(result))
end

local ACTIONS = {
    { "Start mining", startMining },
    { "Stop here", function(id) simple(id, "stop") end },
    { "Return home", function(id) simple(id, "home") end },
    { "Resume", function(id) simple(id, "resume") end },
    { "Pause", function(id) simple(id, "pause") end },
    { "Continue", function(id) simple(id, "resume") end },
    { "Unload", function(id) simple(id, "unload") end },
    { "Refuel", function(id) simple(id, "refuel") end },
    { "Move", moveMenu },
    { "Set position", setPosition },
    { "Go to Y", function(id)
        local y = tonumber(ask("Target Y"))
        if not y then return notify("Number expected.") end
        local ok, result = send(id, "gotoy", { value = y })
        notify((ok and "OK: " or "Failed: ") .. tostring(result))
    end },
    { "Settings", settingsMenu },
    { "Rename", function(id)
        local name = ask("New name")
        if not name or name == "" then return end
        local ok, result = send(id, "name", { value = name })
        notify((ok and "OK: " or "Failed: ") .. tostring(result))
    end },
    { "Discard saved run", function(id) simple(id, "discard") end },
    { "Update turtle", function(id) simple(id, "update") end },
    { "Upload log", function(id) simple(id, "log") end },
    { "Reboot turtle", function(id) simple(id, "reboot") end },
    { "Refresh status", function(id) send(id, "status") end },
}

local function turtleMenu(id)
    local function info()
        local entry = turtles[id]
        local status = entry and entry.status or {}
        return {
            summary(status) .. ageText(entry),
            worldText(status.world),
            ("v%s %s"):format(tostring(status.version), tostring(status.pattern or status.mode or "")),
        }
    end
    local function poll()
        rednet.send(id, { type = "command", command = "status", target = id }, PROTOCOL)
    end
    while true do
        local options = {}
        for _, action in ipairs(ACTIONS) do options[#options + 1] = action[1] end
        poll()
        local choice = choose(nameOf(id), options, info, nil, poll)
        if not choice then return end
        ACTIONS[choice][2](id)
    end
end

local function latestBase()
    local response = http.get("https://api.github.com/repos/tobfal/cc-stripminer/commits/main",
        { ["Accept"] = "application/vnd.github.sha", ["User-Agent"] = "cc-stripminer" })
    if response then
        local sha = (response.readAll() or ""):match("^%x+")
        response.close()
        if sha and #sha >= 7 then return "https://raw.githubusercontent.com/tobfal/cc-stripminer/" .. sha .. "/" end
    end
    return REPO
end

local function changeGroup(first)
    clear()
    header("Group")
    term.setCursorPos(1, 3)
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    print("Like a password: you only")
    print("see turtles of this group.")
    print("Set the same group on your")
    print("turtles (Settings > Group).")
    print("Empty = public.")
    if not first then print("Current: " .. tostring(settings.get("strip.group") or "")) end
    write("> ")
    local value = read() or ""
    settings.set("strip.group", value)
    settings.save()
    PROTOCOL = groupProtocol()
    for id in pairs(turtles) do turtles[id] = nil end
end

local function updateRemote()
    clear()
    print("Updating remote...")
    local base = http and latestBase() or REPO
    for _, path in ipairs({ "config.lua", "remote.lua" }) do
        local stamp = os.epoch and os.epoch("utc") or math.random(1, 1000000000)
        local response = http and http.get(base .. path .. "?t=" .. stamp)
        if not response then
            print("Download failed: " .. path)
        else
            local body = response.readAll() or ""
            response.close()
            if load(body, path) then
                local file = fs.open("/" .. path, "w")
                file.write(body)
                file.close()
                print("Updated " .. path)
            end
        end
    end
    sleep(1)
    os.reboot()
end

local function mainList()
    refresh()
    local selected = 1
    local timer = os.startTimer(5)
    while true do
        local ids = {}
        for id in pairs(turtles) do ids[#ids + 1] = id end
        table.sort(ids, function(a, b) return nameOf(a) < nameOf(b) end)
        if selected > #ids then selected = math.max(1, #ids) end
        clear()
        local group = settings.get("strip.group")
        header(((group and group ~= "") and ("[" .. group .. "] ") or "") .. ("Turtles v%s"):format(version))
        if #ids == 0 then
            writeAt(1, 3, "No turtles found yet.")
            writeAt(1, 4, "R refreshes.")
        end
        local rows = h - 3
        local offset = math.max(0, math.min(selected - rows, #ids - rows))
        for i = offset + 1, math.min(#ids, offset + rows) do
            local id = ids[i]
            local row = 2 + i - offset
            local text = ("%s %s%s"):format(nameOf(id), summary(turtles[id].status), ageText(turtles[id]))
            if i == selected then
                term.setCursorPos(1, row)
                term.setBackgroundColor(accentBg)
                term.clearLine()
                writeAt(1, row, "> " .. text, accentFg, accentBg)
            else
                writeAt(1, row, "  " .. text)
            end
        end
        writeAt(1, h, "R:ref G:grp U:upd Q:quit", colors.lightGray)
        local event, a, b, c = os.pullEvent()
        if event == "rednet_message" and c == PROTOCOL then
            remember(a, b)
        elseif event == "timer" and a == timer then
            rednet.broadcast({ type = "command", command = "status" }, PROTOCOL)
            timer = os.startTimer(5)
        elseif event == "key" then
            if a == keys.up and #ids > 0 then
                selected = selected == 1 and #ids or selected - 1
            elseif a == keys.down and #ids > 0 then
                selected = selected % #ids + 1
            elseif (a == keys.enter or a == keys.numPadEnter) and ids[selected] then
                turtleMenu(ids[selected])
                timer = os.startTimer(1)
            elseif a == keys.r then
                refresh()
            elseif a == keys.u then
                updateRemote()
            elseif a == keys.g then
                changeGroup(false)
                refresh()
            elseif a == keys.q then
                clear()
                return
            end
        end
    end
end

if settings.get("strip.group") == nil then changeGroup(true) end
mainList()
