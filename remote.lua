local BASE_PROTOCOL = "stripminer"
local REACTOR_BASE = "reactor"
local DISPLAY_BASE = "display"
local ME_BASE = "me"
local FUSION_BASE = "fusion"
local MATRIX_BASE = "matrix"

local function groupProtocol(base)
    local group = settings.get("strip.group")
    if type(group) == "string" and group ~= "" then return (base or BASE_PROTOCOL) .. ":" .. group end
    return base or BASE_PROTOCOL
end

local PROTOCOL = groupProtocol()
local REACTOR_PROTOCOL = groupProtocol(REACTOR_BASE)
local DISPLAY_PROTOCOL = groupProtocol(DISPLAY_BASE)
local ME_PROTOCOL = groupProtocol(ME_BASE)
local FUSION_PROTOCOL = groupProtocol(FUSION_BASE)
local MATRIX_PROTOCOL = groupProtocol(MATRIX_BASE)
local ME_OFFLINE = 30
local REACTOR_OFFLINE = 15
local DISPLAY_OFFLINE = 150
local PROGRAM_NAMES = { dashboard = "turtle dashboard", reactordisplay = "power display", medisplay = "ME display", gateway = "web gateway", display = "display" }
local VIEW_LABELS = { turtles = "turtles", fission = "fission", reactor = "fission", me = "ME" }
local FACINGS = { [0] = "N", [1] = "E", [2] = "S", [3] = "W" }
local OFFLINE_SECONDS = 90
local LOW_FUEL = 2000
local ALWAYS_WAIT = { log = true, ores = true, config = true, diag = true }
local LONG_COMMANDS = { log = 30, move = 120, gotoy = 300, update = 30, unload = 30, refuel = 30, find = 30, craft = 20, diag = 30, laser = 20 }

local PHASE_COLORS = {
    mining = colors.lime, idle = colors.lightGray, paused = colors.yellow, waiting = colors.orange,
    chest_full = colors.red, returning = colors.cyan, done = colors.lightBlue,
}

local config
do
    local ok, loaded = pcall(dofile, "/config.lua")
    if ok and type(loaded) == "table" then config = loaded end
end
local version = config and tostring(config.version) or "?"

local function updateRemote(force)
    if not config or type(config.selfUpdate) ~= "function" then return nil, "config.lua missing or outdated" end
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.yellow)
    term.clear()
    term.setCursorPos(1, 1)
    print(force and "Updating remote..." or "Checking for updates...")
    local updated, info = config.selfUpdate("remote", force)
    if updated then
        print("Updated to v" .. tostring(info) .. ", rebooting...")
        sleep(0.5)
        os.reboot()
    end
    return updated, info
end

updateRemote(false)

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
local reactors = {}
local fusions = {}
local matrices = {}
local displays = {}
local storages = {}
local jobs = {}
local results = {}
local messages = {}
local toast

local function clear()
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
end

local function writeAt(x, y, text, fg, bg)
    if y < 1 or y > h or x > w then return end
    term.setCursorPos(x, y)
    term.setTextColor(fg or colors.white)
    term.setBackgroundColor(bg or colors.black)
    term.write(tostring(text):sub(1, w - x + 1))
end

local function header(text, right)
    term.setCursorPos(1, 1)
    term.setBackgroundColor(accentBg)
    term.clearLine()
    writeAt(1, 1, text, accentFg, accentBg)
    if right then writeAt(w - #right + 1, 1, right, accentFg, accentBg) end
end

local function wrap(text, width)
    local lines, line = {}, ""
    for word in tostring(text):gmatch("%S+") do
        if line ~= "" and #line + #word + 1 > width then
            lines[#lines + 1] = line
            line = word
        else
            line = line == "" and word or (line .. " " .. word)
        end
    end
    if line ~= "" then lines[#lines + 1] = line end
    return lines
end

local function nameOf(id)
    local entry = turtles[id] or reactors[id] or fusions[id] or displays[id] or storages[id] or matrices[id]
    return (entry and entry.status.label) or ("#" .. id)
end

local function short(value)
    if type(value) ~= "number" then return "?" end
    local abs = math.abs(value)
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

local function reactorState(entry)
    local quiet = os.clock() - entry.seen
    if quiet > REACTOR_OFFLINE then return ("no signal %dm"):format(math.floor(quiet / 60)), colors.gray end
    local status = entry.status
    local reactor = status.reactor or {}
    if not reactor.online then return "not found", colors.gray end
    if reactor.active then return "running", colors.lime end
    if tostring(status.state):find("^SCRAM") then return "scram", status.stateColor or colors.red end
    if status.mode == "auto" then return "waiting", colors.orange end
    return "stopped", colors.lightGray
end

local function fusionState(entry)
    local quiet = os.clock() - entry.seen
    if quiet > REACTOR_OFFLINE then return ("no signal %dm"):format(math.floor(quiet / 60)), colors.gray end
    local status = entry.status
    local fusion = status.fusion or {}
    if not fusion.online then return "not found", colors.gray end
    local state = tostring(status.state or "?")
    if state == "IGNITION LOST" then return "ignition lost", colors.red end
    if state:find("^LOW FUEL") then return "low fuel", colors.orange end
    if state == "SAVING FUEL" then return "saving fuel", colors.yellow end
    if fusion.ignited then return "running", colors.lime end
    if (fusion.injection or 0) <= 0 then return "stopped", colors.lightGray end
    return "not ignited", colors.lightGray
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

local function stateOf(entry)
    local status = entry.status
    local quiet = os.clock() - entry.seen
    if quiet > OFFLINE_SECONDS then return ("no signal %dm"):format(math.floor(quiet / 60)), colors.gray end
    if status.phase == "chest_full" then return "chest full", colors.red end
    if status.phase == "waiting" then return "out of fuel", colors.orange end
    if type(status.fuel) == "number" and status.fuel < LOW_FUEL and status.phase ~= "idle" then
        return "low fuel", colors.yellow
    end
    local phase = tostring(status.phase or "?")
    local label = phase:gsub("_", " ")
    if status.saved then label = label .. " (saved)" end
    return label, PHASE_COLORS[phase] or colors.white
end

local function worldText(world)
    if type(world) ~= "table" then return "pos unknown" end
    return ("%d %d %d %s"):format(world.x, world.y, world.z, FACINGS[world.facing] or "?")
end

local function activeJob(id)
    for i = #jobs, 1, -1 do
        local job = jobs[i]
        if job.id == id and (job.state == "sending" or job.state == "running") then return job end
    end
    return nil
end

local function remember(id, message, protocol)
    if type(message) ~= "table" or message.type ~= "status" then return end
    if protocol == REACTOR_PROTOCOL then
        if message.kind == "reactor" then reactors[id] = { status = message, seen = os.clock() } end
    elseif protocol == DISPLAY_PROTOCOL then
        if message.kind == "display" then displays[id] = { status = message, seen = os.clock() } end
    elseif protocol == FUSION_PROTOCOL then
        if message.kind == "fusion" then fusions[id] = { status = message, seen = os.clock() } end
    elseif protocol == MATRIX_PROTOCOL then
        if message.kind == "matrix" then matrices[id] = { status = message, seen = os.clock() } end
    elseif protocol == ME_PROTOCOL then
        if message.kind == "me" then storages[id] = { status = message, seen = os.clock() } end
    else
        turtles[id] = { status = message, seen = os.clock() }
    end
end

local function finish(job, ok, text, data)
    if job.state == "done" or job.state == "failed" then return end
    job.state = ok and "done" or "failed"
    job.result = tostring(text)
    job.data = data
    job.finished = os.clock()
    rednet.send(job.id, { type = "command", command = "status" }, job.protocol or PROTOCOL)
    if job.silent then return end
    results[job.id] = { ok = ok, text = job.label .. ": " .. job.result, t = os.clock() }
    local text = nameOf(job.id) .. " " .. job.label .. ": " .. job.result
    table.insert(messages, 1, { ok = ok, text = text, time = (config and type(config.date) == "function") and config.date("%H:%M") or os.date("%H:%M") })
    while #messages > 40 do table.remove(messages) end
    local burst = (toast and os.clock() - toast.t < 10) and (toast.burst or 1) + 1 or 1
    toast = { ok = ok, text = text, t = os.clock(), burst = burst }
end

local function startJob(id, command, extra, label)
    local job = {
        id = id,
        command = command,
        label = label or command,
        message = { type = "command", command = command, target = id, seq = math.random(1, 2 ^ 30) },
        protocol = (reactors[id] and REACTOR_PROTOCOL) or (fusions[id] and FUSION_PROTOCOL) or (displays[id] and DISPLAY_PROTOCOL) or (storages[id] and ME_PROTOCOL) or (matrices[id] and MATRIX_PROTOCOL) or PROTOCOL,
        state = "sending",
        started = os.clock(),
        deadline = os.clock() + 180,
        lastSend = os.clock(),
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
                local mining = turtles[sender] and turtles[sender].status.phase ~= "idle"
                if reply.ok == false then
                    local reason = mining and "not possible while mining, stop it first" or "turtle does not know it"
                    if reactors[sender] or fusions[sender] then reason = "reactor does not know it, update it" end
                    if displays[sender] then reason = "display does not know it" end
                    if storages[sender] then reason = "ME bridge does not know it, update it" end
                    if matrices[sender] then reason = "matrix computer does not know it, update it" end
                    finish(job, false, reason)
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
    local nowClock = os.clock()
    for _, job in ipairs(jobs) do
        if job.state == "sending" and nowClock - job.lastSend >= 0.5 then
            rednet.send(job.id, job.message, job.protocol or PROTOCOL)
            job.lastSend = nowClock
        end
        if (job.state == "sending" or job.state == "running") and nowClock > job.deadline then
            if job.state == "sending" then
                finish(job, false, "no answer")
            else
                finish(job, true, "no result yet, check its status")
            end
        end
    end
    for i = #jobs, 1, -1 do
        if jobs[i].finished and nowClock - jobs[i].finished > 5 then table.remove(jobs, i) end
    end
end

local function poll()
    rednet.broadcast({ type = "command", command = "status" }, PROTOCOL)
    rednet.broadcast({ type = "command", command = "status" }, REACTOR_PROTOCOL)
    rednet.broadcast({ type = "command", command = "status" }, DISPLAY_PROTOCOL)
    rednet.broadcast({ type = "command", command = "status" }, ME_PROTOCOL)
    rednet.broadcast({ type = "command", command = "status" }, FUSION_PROTOCOL)
    rednet.broadcast({ type = "command", command = "status" }, MATRIX_PROTOCOL)
end

local tickTimer, lastTick, ticks = nil, -10, 0

local function ensureTimer()
    if os.clock() - lastTick > 2 then
        tickTimer = os.startTimer(0.5)
        lastTick = os.clock()
    end
end

local function handleEvent(event, a, b, c)
    if event == "rednet_message" and (c == PROTOCOL or c == REACTOR_PROTOCOL or c == DISPLAY_PROTOCOL or c == ME_PROTOCOL or c == FUSION_PROTOCOL or c == MATRIX_PROTOCOL) then
        remember(a, b, c)
        onReply(a, b)
        return true
    elseif event == "timer" and a == tickTimer then
        lastTick = os.clock()
        tickTimer = os.startTimer(0.5)
        ticks = ticks + 1
        jobTick()
        if ticks % 10 == 0 then poll() end
        return ticks % 2 == 0
    end
    return false
end

local function drawToast()
    if toast and os.clock() - toast.t < 10 then
        local text = toast.text
        if (toast.burst or 1) > 1 then text = ("(+%d more, M) "):format(toast.burst - 1) .. text end
        local lines = wrap(text, w)
        local color = toast.ok and colors.lime or colors.red
        local top = h - math.min(2, #lines) + 1
        for i = 1, math.min(2, #lines) do
            term.setCursorPos(1, top + i - 1)
            term.setBackgroundColor(colors.gray)
            term.clearLine()
            writeAt(1, top + i - 1, lines[i], color, colors.gray)
        end
        return math.min(2, #lines)
    end
    return 0
end

local function notify(text)
    while true do
        clear()
        header("Result")
        for i, line in ipairs(wrap(text, w)) do writeAt(1, 2 + i, line) end
        writeAt(1, h, "Press any key", colors.lightGray)
        ensureTimer()
        local event, a, b, c = os.pullEvent()
        if event == "key" or event == "mouse_click" then return end
        handleEvent(event, a, b, c)
    end
end

local function ask(prompt, hint)
    clear()
    header(prompt)
    if hint then writeAt(1, 2, hint, colors.lightGray) end
    term.setCursorPos(1, 4)
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    write("> ")
    local value = read()
    ensureTimer()
    return value
end

local function waitJob(job, title)
    while true do
        if job.state == "done" or job.state == "failed" then return job end
        clear()
        header(title)
        writeAt(1, 3, "Waiting for " .. nameOf(job.id))
        local mining = turtles[job.id] and turtles[job.id].status.phase ~= "idle"
        if job.state == "sending" and mining then
            writeAt(1, 4, "Mining turtles answer at", colors.lightGray)
            writeAt(1, 5, "their next check-in.", colors.lightGray)
        else
            writeAt(1, 4, "Working...", colors.lightGray)
        end
        writeAt(1, 7, ("%ds"):format(math.floor(os.clock() - job.started)), colors.lightGray)
        writeAt(1, h, "Bksp: continue in background", colors.lightGray)
        ensureTimer()
        local event, a, b, c = os.pullEvent()
        if event == "key" and a == keys.backspace then return nil end
        handleEvent(event, a, b, c)
    end
end

local function choose(title, source, info, hint)
    local selected = 1
    while true do
        local options = type(source) == "function" and source() or source
        selected = math.max(1, math.min(selected, #options))
        clear()
        header(title)
        local y = 2
        local lines = type(info) == "function" and info() or info or {}
        for _, line in ipairs(lines) do
            if type(line) == "table" then
                writeAt(1, y, line[1], line[2] or colors.lightGray)
            else
                writeAt(1, y, line, colors.lightGray)
            end
            y = y + 1
        end
        local toastRows = drawToast()
        local rows = h - y - math.max(toastRows, 0)
        local offset = math.max(0, math.min(selected - rows, #options - rows))
        for i = offset + 1, math.min(#options, offset + rows) do
            local row = y + i - offset - 1
            local option = options[i]
            local label = type(option) == "table" and option[1] or option
            local color = type(option) == "table" and option[2] or colors.white
            if i == selected then
                term.setCursorPos(1, row)
                term.setBackgroundColor(accentBg)
                term.clearLine()
                writeAt(1, row, "> " .. label, accentFg, accentBg)
            else
                writeAt(1, row, "  " .. label, color)
            end
        end
        if toastRows == 0 then writeAt(1, h, hint or "Enter ok  Bksp back", colors.lightGray) end
        ensureTimer()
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
        elseif event == "mouse_click" then
            local index = c - y + 1 + offset
            if index >= 1 and index <= #options and c >= y and c < y + rows then return index end
        else
            handleEvent(event, a, b, c)
        end
    end
end

local function parseValue(text)
    if text == "true" or text == "on" then return true end
    if text == "false" or text == "off" then return false end
    return tonumber(text) or text
end

local SETTINGS = {
    { key = "targets", label = "Target ores", picker = true },
    { key = "pattern", label = "Pattern", hint = "line or strip" },
    { key = "geoLength", label = "Line length", hint = "0 = endless" },
    { key = "branches", label = "Branches", hint = "0 = endless" },
    { key = "length", label = "Branch length" },
    { key = "spacing", label = "Spacing" },
    { key = "dropTrash", label = "Drop trash", hint = "on or off" },
    { key = "veinMine", label = "Vein mining", hint = "on or off" },
    { key = "geoScan", label = "Geo scanner", hint = "on or off" },
    { key = "fuelFromChest", label = "Fuel from chest", hint = "on or off" },
    { key = "yRange", label = "Max Y offset" },
    { key = "refuelTarget", label = "Refuel to" },
    { key = "minFuel", label = "Min fuel" },
    { key = "commInterval", label = "Check-in every N moves" },
    { key = "group", label = "Group (password)" },
}

local function orePicker(id)
    if not (config and config.pickOres) then return notify("Update the remote first (U).") end
    local request = startJob(id, "ores", nil, "ore list")
    request.silent = true
    local job = waitJob(request, "Loading ore list")
    if not job then return end
    if job.state ~= "done" or type(job.data) ~= "table" then return notify("Failed: " .. tostring(job.result)) end
    local selected = config.pickOres(config.targetSet(job.data.targets) or {}, job.data.ores, handleEvent)
    ensureTimer()
    if not selected then return end
    local value = config.targetText(selected)
    startJob(id, "set", { key = "targets", value = value }, "targets " .. (value == "" and "all" or value))
end

local function settingText(value)
    if value == true then return "on" end
    if value == false then return "off" end
    if value == nil then return "?" end
    if value == "" then return "-" end
    return tostring(value)
end

local function settingsMenu(id)
    local request = startJob(id, "config", nil, "settings")
    request.silent = true
    local job = waitJob(request, "Loading settings")
    local values = job and job.state == "done" and type(job.data) == "table" and job.data.values or nil
    local options = {}
    for _, entry in ipairs(SETTINGS) do
        if values then
            local value = settingText(values[entry.key])
            if entry.key == "targets" and value == "-" then value = "all" end
            local room = w - 4 - #entry.label
            if #value > room then value = value:sub(1, math.max(1, room - 2)) .. ".." end
            options[#options + 1] = entry.label .. string.rep(" ", math.max(1, w - 3 - #entry.label - #value)) .. value
        else
            options[#options + 1] = entry.label
        end
    end
    local info = nil
    if not values then info = { { "current values unknown", colors.gray } } end
    local choice = choose("Settings: " .. nameOf(id), options, info)
    if not choice then return end
    local entry = SETTINGS[choice]
    if entry.picker then return orePicker(id) end
    local text = ask(entry.label, entry.hint)
    if not text or text == "" then return end
    startJob(id, "set", { key = entry.key, value = parseValue(text) }, entry.label .. " = " .. text)
end

local MOVE_DIRS = { u = "up", d = "down", f = "forward", b = "back", l = "left", r = "right" }

local function moveMenu(id)
    local dirText = ask("Move direction", "u/d/f/b/l/r")
    local dir = dirText and MOVE_DIRS[dirText:lower():sub(1, 1)]
    if not dir then return notify("Unknown direction.") end
    local count = tonumber(ask("Blocks")) or 1
    startJob(id, "move", { dir = dir, count = count }, ("move %s %d"):format(dir, count))
end

local function setPosition(id)
    local x = tonumber(ask("X", "from F3"))
    local y = tonumber(ask("Y", "from F3"))
    local z = tonumber(ask("Z", "from F3"))
    local facing = ask("Facing", "n/e/s/w")
    if not (x and y and z and facing and facing ~= "") then return notify("Invalid input.") end
    startJob(id, "setpos", { x = x, y = y, z = z, facing = facing }, "set position")
end

local function startMining(id)
    local status = turtles[id] and turtles[id].status or {}
    if status.saved then
        local choice = choose("Saved run exists", { "Resume it", "Start new run" })
        if choice == 1 then return startJob(id, "resume") end
        if choice ~= 2 then return end
        return startJob(id, "start", { force = true }, "start new run")
    end
    startJob(id, "start", nil, "start")
end

local function gotoY(id)
    local y = tonumber(ask("Go to Y", "digs straight up or down"))
    if not y then return notify("Number expected.") end
    startJob(id, "gotoy", { value = y }, "go to Y " .. y)
end

local function rename(id)
    local name = ask("New name")
    if not name or name == "" then return end
    startJob(id, "name", { value = name }, "rename")
end

local function minedView(id)
    local offset = 0
    while true do
        local entry = turtles[id]
        local mined = entry and type(entry.status.stats) == "table" and entry.status.stats.mined or {}
        local targets = {}
        for name in tostring(entry and entry.status.targets or ""):gmatch("[^,%s]+") do targets[name] = true end
        local list = {}
        for name, count in pairs(mined) do list[#list + 1] = { name = name, count = count } end
        table.sort(list, function(a, b) return a.count > b.count end)
        clear()
        header("Mined: " .. nameOf(id))
        writeAt(1, 2, "this run, unloaded to chest", colors.gray)
        if #list == 0 then writeAt(1, 4, "nothing unloaded yet", colors.lightGray) end
        local rows = h - 3
        offset = math.max(0, math.min(offset, #list - rows))
        for i = 1, rows do
            local item = list[offset + i]
            if item then
                local count = tostring(item.count)
                writeAt(1, 2 + i, item.name:sub(1, w - #count - 1), targets[item.name] and colors.lime or colors.white)
                writeAt(w - #count + 1, 2 + i, count, colors.lightGray)
            end
        end
        writeAt(1, h, "Up/Down scroll  Bksp back", colors.lightGray)
        ensureTimer()
        local event, a, b, c = os.pullEvent()
        if event == "key" then
            if a == keys.up then
                offset = offset - 1
            elseif a == keys.down then
                offset = offset + 1
            elseif a == keys.backspace then
                return
            end
        elseif event == "mouse_scroll" then
            offset = offset + a
        else
            handleEvent(event, a, b, c)
        end
    end
end

local function simple(command, label)
    return function(id) startJob(id, command, nil, label) end
end

local function actionsFor(id)
    local entry = turtles[id]
    local status = entry and entry.status or {}
    local list = {}
    local function add(label, fn, color) list[#list + 1] = { label, fn, color } end
    if status.phase == "idle" or not status.phase then
        add(status.saved and "Start / resume" or "Start mining", startMining, colors.lime)
        if status.saved then
            add("Return home", simple("home", "home"))
            add("Discard saved run", simple("discard", "discard"), colors.orange)
        end
        add("Go to Y", gotoY)
        add("Move", moveMenu)
        add("Set position", setPosition)
        add("Settings", settingsMenu)
        add("Refuel", simple("refuel"))
        add("Unload", simple("unload"))
        add("Rename", rename)
    else
        if status.phase == "paused" then
            add("Continue", simple("resume", "continue"), colors.lime)
        else
            add("Pause", simple("pause"), colors.yellow)
        end
        add("Stop here", simple("stop"), colors.orange)
        add("Return home", simple("home", "home"))
        add("Unload", simple("unload"))
        add("Refuel", simple("refuel"))
        add("Mined items", minedView)
    end
    add(outdated(status) and ("Update to v" .. version) or "Update", simple("update"), outdated(status) and colors.orange or nil)
    add("Upload log", simple("log", "log"))
    add("Reboot", simple("reboot"))
    return list
end

local function turtleMenu(id)
    local function info()
        local entry = turtles[id]
        if not entry then return { "unknown turtle" } end
        local status = entry.status
        local state, color = stateOf(entry)
        local lines = {
            { state, color },
            { worldText(status.world) },
            { ("Fuel %s"):format(tostring(status.fuel)) },
            { "Targets " .. ((status.targets or "") == "" and "all ores" or status.targets), (status.targets or "") ~= "" and colors.lime or nil },
            { ("v%s%s"):format(tostring(status.version), outdated(status) and " (outdated)" or ""), outdated(status) and colors.orange or nil },
        }
        local job = activeJob(id)
        if job then
            lines[#lines + 1] = { ("%s: %s %ds"):format(job.label, job.state, math.floor(os.clock() - job.started)), colors.yellow }
        elseif results[id] and os.clock() - results[id].t < 120 then
            lines[#lines + 1] = { results[id].text, results[id].ok and colors.lime or colors.red }
        end
        return lines
    end
    while true do
        local actions
        local function options()
            actions = actionsFor(id)
            local list = {}
            for _, action in ipairs(actions) do list[#list + 1] = { action[1], action[3] } end
            return list
        end
        local choice = choose(nameOf(id), options, info)
        if not choice then return end
        if actions[choice] then actions[choice][2](id) end
    end
end

local function reactorSettings(id)
    local request = startJob(id, "config", nil, "settings")
    request.silent = true
    local job = waitJob(request, "Loading limits")
    if not job then return end
    local list = job.state == "done" and type(job.data) == "table" and job.data.list or nil
    if type(list) ~= "table" then return notify("Failed: " .. tostring(job.result)) end
    local options = {}
    for _, entry in ipairs(list) do
        local label, value = tostring(entry.label), tostring(entry.value)
        local room = w - 4 - #label
        if #value > room then value = value:sub(1, math.max(1, room - 2)) .. ".." end
        options[#options + 1] = label .. string.rep(" ", math.max(1, w - 3 - #label - #value)) .. value
    end
    local choice = choose("Limits: " .. nameOf(id), options)
    if not choice then return end
    local entry = list[choice]
    local text = ask(tostring(entry.label), entry.hint)
    if not text or text == "" then return end
    startJob(id, "set", { key = entry.key, value = text }, tostring(entry.label) .. " = " .. text)
end

local function reactorBurn(id)
    local status = reactors[id] and reactors[id].status or {}
    local reactor = status.reactor or {}
    local value = tonumber(ask("Burn rate", ("now %s, max %s mB/t"):format(short(reactor.burn), short(reactor.maxBurn))))
    if not value then return notify("Number expected.") end
    startJob(id, "burn", { value = value }, "burn rate " .. short(value))
end

local function reactorAuto(id)
    local status = reactors[id] and reactors[id].status or {}
    local value = not status.autoRestart
    startJob(id, "set", { key = "autoRestart", value = value }, "auto restart " .. (value and "on" or "off"))
end

local function reactorEvents(id)
    local offset = 0
    while true do
        local entry = reactors[id] or fusions[id] or storages[id] or matrices[id]
        local list = entry and type(entry.status.events) == "table" and entry.status.events or {}
        local lines = {}
        for _, event in ipairs(list) do
            for i, line in ipairs(wrap(tostring(event.t) .. " " .. tostring(event.text), w)) do
                lines[#lines + 1] = { line, i == 1 and (event.color or colors.white) or colors.lightGray }
            end
        end
        clear()
        header("Events: " .. nameOf(id))
        if #lines == 0 then writeAt(1, 3, "No events yet.", colors.lightGray) end
        local rows = h - 2
        offset = math.max(0, math.min(offset, #lines - rows))
        for i = 1, rows do
            local line = lines[offset + i]
            if line then writeAt(1, 1 + i, line[1], line[2]) end
        end
        writeAt(1, h, "Up/Down scroll  Bksp back", colors.lightGray)
        ensureTimer()
        local event, a, b, c = os.pullEvent()
        if event == "key" then
            if a == keys.up then
                offset = offset - 1
            elseif a == keys.down then
                offset = offset + 1
            elseif a == keys.backspace then
                return
            end
        elseif event == "mouse_scroll" then
            offset = offset + a
        else
            handleEvent(event, a, b, c)
        end
    end
end

local function reactorActions(id)
    local status = reactors[id] and reactors[id].status or {}
    local reactor = status.reactor or {}
    local list = {}
    local function add(label, fn, color) list[#list + 1] = { label, fn, color } end
    if reactor.active then
        add("SCRAM / stop", simple("stop", "stop"), colors.red)
    else
        add("Start", simple("start"), colors.lime)
        if status.mode == "auto" then add("Stop, no restart", simple("stop", "stop"), colors.orange) end
    end
    add("Burn rate", reactorBurn)
    add("Auto restart: " .. (status.autoRestart and "on" or "off"), reactorAuto)
    add("Safety limits", reactorSettings)
    add("Events", reactorEvents)
    add("Upload log", simple("log", "log"))
    add("Rename", rename)
    add(outdated(status) and ("Update to v" .. version) or "Update", simple("update"), outdated(status) and colors.orange or nil)
    add("Reboot", simple("reboot"))
    return list
end

local function reactorMenu(id)
    local function info()
        local entry = reactors[id]
        if not entry then return { "unknown fission reactor" } end
        local status = entry.status
        local reactor, boiler, turbine = status.reactor or {}, status.boiler or {}, status.turbine or {}
        local _, color = reactorState(entry)
        local state = os.clock() - entry.seen > REACTOR_OFFLINE and "no signal" or tostring(status.state or "?")
        local lines = {}
        for _, line in ipairs(wrap(state, w)) do lines[#lines + 1] = { line, color } end
        if status.detail then lines[#lines + 1] = { status.detail, colors.lightGray } end
        lines[#lines + 1] = { ("%sK  damage %s%%"):format(short(reactor.temp), short(reactor.damage)), (reactor.damage or 0) > 0 and colors.red or nil }
        lines[#lines + 1] = { ("Burn %s/%s set %s"):format(short(reactor.actual), short(reactor.maxBurn), short(reactor.burn)) }
        lines[#lines + 1] = { ("Fuel %s Cool %s Waste %s"):format(pct(reactor.fuel), pct(reactor.coolant), pct(reactor.waste)) }
        if boiler.online then lines[#lines + 1] = { ("Boil %s Water %s"):format(short(boiler.boil), pct(boiler.water)) } end
        if turbine.online then
            lines[#lines + 1] = { ("Prod %s Used %s FE/t"):format(short(turbine.production), short(turbine.usage)) }
            local net = (turbine.production or 0) - (turbine.usage or 0)
            lines[#lines + 1] = { ("Net %s%s FE/t  Energy %s"):format(net >= 0 and "+" or "", short(net), pct(turbine.energy)), net >= 0 and colors.lime or colors.orange }
        end
        local job = activeJob(id)
        if job then
            lines[#lines + 1] = { ("%s: %s %ds"):format(job.label, job.state, math.floor(os.clock() - job.started)), colors.yellow }
        elseif results[id] and os.clock() - results[id].t < 120 then
            lines[#lines + 1] = { results[id].text, results[id].ok and colors.lime or colors.red }
        end
        return lines
    end
    while true do
        local actions
        local function options()
            actions = reactorActions(id)
            local list = {}
            for _, action in ipairs(actions) do list[#list + 1] = { action[1], action[3] } end
            return list
        end
        local choice = choose(nameOf(id), options, info)
        if not choice then return end
        if actions[choice] then actions[choice][2](id) end
    end
end

local function fusionInjection(id)
    local status = fusions[id] and fusions[id].status or {}
    local fusion = status.fusion or {}
    local value = tonumber(ask("Injection rate", ("now %s, target %s, even 0 to 98"):format(short(fusion.injection), short(status.target))))
    if not value then return notify("Number expected.") end
    startJob(id, "injection", { value = value }, "injection " .. short(value))
end

local function fusionActions(id)
    local status = fusions[id] and fusions[id].status or {}
    local fusion = status.fusion or {}
    local list = {}
    local function add(label, fn, color) list[#list + 1] = { label, fn, color } end
    local running = (fusion.injection or 0) > 0
    local laser = status.laser or {}
    if not running then add("Start (injection " .. short(status.target) .. ")", simple("start"), colors.lime) end
    if running and not fusion.ignited and laser.online then
        add("Fire laser (" .. pct(laser.filled) .. ")", function()
            if not fusion.hohlraum or fusion.hohlraumFull == false then
                local answer = choose(fusion.hohlraum and "Hohlraum not full" or "No hohlraum", { "Back", "Fire anyway" },
                    { fusion.hohlraum and "The hohlraum is not full," or "The reactor has no hohlraum,", "so it will not ignite." })
                if answer == 2 then startJob(id, "laser", { force = true }, "laser") end
                return
            end
            startJob(id, "laser", nil, "laser")
        end, colors.orange)
    end
    add("Injection rate", fusionInjection)
    add("Save fuel: " .. (status.saveFuel and "on" or "off"), function()
        local value = not status.saveFuel
        startJob(id, "set", { key = "saveFuel", value = value }, "save fuel " .. (value and "on" or "off"))
    end)
    add("Limits", reactorSettings)
    add("Events", reactorEvents)
    add("Upload log", simple("log", "log"))
    add("Rename", rename)
    add(outdated(status) and ("Update to v" .. version) or "Update", simple("update"), outdated(status) and colors.orange or nil)
    add("Reboot", simple("reboot"))
    if running then
        add("Stop (injection 0)", function()
            local answer = choose("Stop " .. nameOf(id) .. "?", { "No, keep it burning", { "Yes, injection 0", colors.red } },
                { "The reaction goes out and", "needs a new hohlraum and", "the laser to start again." })
            if answer == 2 then startJob(id, "stop", nil, "stop") end
        end, colors.red)
    end
    return list
end

local function fusionPower(status)
    local fusion, turbine = status.fusion or {}, status.turbine or {}
    if turbine.online then return turbine.production end
    return fusion.production
end

local function fusionMenu(id)
    local function info()
        local entry = fusions[id]
        if not entry then return { "unknown fusion reactor" } end
        local status = entry.status
        local fusion, turbine = status.fusion or {}, status.turbine or {}
        local _, color = fusionState(entry)
        local state = os.clock() - entry.seen > REACTOR_OFFLINE and "no signal" or tostring(status.state or "?")
        local lines = {}
        for _, line in ipairs(wrap(state, w)) do lines[#lines + 1] = { line, color } end
        if status.detail then
            for _, line in ipairs(wrap(status.detail, w)) do lines[#lines + 1] = { line, colors.lightGray } end
        end
        lines[#lines + 1] = { ("Plasma %sK ign %sK"):format(short(fusion.plasma), short(fusion.ignition)) }
        lines[#lines + 1] = { ("Inject %s target %s min %s"):format(short(fusion.injection), short(status.target), short(fusion.minInjection)) }
        lines[#lines + 1] = { ("D %s T %s DT %s"):format(pct(fusion.deuterium), pct(fusion.tritium), pct(fusion.dtFuel)) }
        lines[#lines + 1] = { ("Prod %s FE/t Energy %s"):format(short(fusionPower(status)), pct(turbine.online and turbine.energy or fusion.energy)) }
        local laser = status.laser or {}
        if laser.online then
            local ready = fusion.hohlraum and fusion.hohlraumFull ~= false
            local hohlraum = not fusion.hohlraum and "none" or (fusion.hohlraumFull == false and ("fuel " .. short(fusion.hohlraumFuel)) or "full")
            lines[#lines + 1] = { ("Laser %s Hohlraum %s"):format(pct(laser.filled), hohlraum), ready and nil or colors.orange }
        end
        local job = activeJob(id)
        if job then
            lines[#lines + 1] = { ("%s: %s %ds"):format(job.label, job.state, math.floor(os.clock() - job.started)), colors.yellow }
        elseif results[id] and os.clock() - results[id].t < 120 then
            lines[#lines + 1] = { results[id].text, results[id].ok and colors.lime or colors.red }
        end
        return lines
    end
    while true do
        local actions
        local function options()
            actions = fusionActions(id)
            local list = {}
            for _, action in ipairs(actions) do list[#list + 1] = { action[1], action[3] } end
            return list
        end
        local choice = choose(nameOf(id), options, info)
        if not choice then return end
        if actions[choice] then actions[choice][2](id) end
    end
end

local function problemRank(id)
    local entry = turtles[id]
    local status = entry.status
    if os.clock() - entry.seen > OFFLINE_SECONDS then return 1 end
    if status.phase == "chest_full" or status.phase == "waiting" then return 1 end
    if type(status.fuel) == "number" and status.fuel < LOW_FUEL and status.phase ~= "idle" then return 1 end
    return 2
end

local function sortedIds()
    local ids = {}
    for id in pairs(turtles) do ids[#ids + 1] = id end
    table.sort(ids, function(a, b)
        local ra, rb = problemRank(a), problemRank(b)
        if ra ~= rb then return ra < rb end
        return nameOf(a) < nameOf(b)
    end)
    return ids
end

local messageView
local collectDiag

local function allMenu()
    local turtleIds = sortedIds()
    local everything = {}
    for _, id in ipairs(turtleIds) do everything[#everything + 1] = id end
    for id in pairs(reactors) do everything[#everything + 1] = id end
    for id in pairs(fusions) do everything[#everything + 1] = id end
    for id in pairs(displays) do everything[#everything + 1] = id end
    for id in pairs(storages) do everything[#everything + 1] = id end
    for id in pairs(matrices) do everything[#everything + 1] = id end
    if #everything == 0 then return notify("Nothing found yet.") end
    local old = {}
    for _, id in ipairs(everything) do
        local entry = turtles[id] or reactors[id] or fusions[id] or displays[id] or storages[id] or matrices[id]
        if outdated(entry.status) then old[#old + 1] = id end
    end
    local logIds = {}
    for _, id in ipairs(turtleIds) do logIds[#logIds + 1] = id end
    local reactorCount, storageCount = 0, 0
    for _, group in ipairs({ reactors, fusions }) do
        for id in pairs(group) do
            logIds[#logIds + 1] = id
            reactorCount = reactorCount + 1
        end
    end
    for _, group in ipairs({ storages, matrices }) do
        for id in pairs(group) do
            logIds[#logIds + 1] = id
            storageCount = storageCount + 1
        end
    end
    local displayCount = 0
    for _ in pairs(displays) do displayCount = displayCount + 1 end
    local options = {
        { ("Update outdated (%d)"):format(#old), #old > 0 and colors.orange or colors.gray },
        { ("Update all (%d)"):format(#everything) },
        { "Pause all mining", colors.yellow },
        { "Continue all paused", colors.lime },
        { ("Upload all logs (%d)"):format(#logIds) },
        { ("Reboot all displays (%d)"):format(displayCount) },
        { ("Upload diagnostics (%d)"):format(#everything), colors.lightBlue },
        { "Messages" },
    }
    local info = { ("Remote v%s"):format(version), ("%d turtles %d reactors"):format(#turtleIds, reactorCount), ("%d storage %d displays"):format(storageCount, displayCount) }
    local choice = choose("All devices", options, info)
    if choice == 1 then
        if #old == 0 then return notify("Everything is on v" .. version .. ".") end
        for _, id in ipairs(old) do startJob(id, "update") end
    elseif choice == 2 then
        for _, id in ipairs(everything) do startJob(id, "update") end
    elseif choice == 3 then
        for _, id in ipairs(turtleIds) do
            if turtles[id].status.phase ~= "idle" and turtles[id].status.phase ~= "paused" then startJob(id, "pause") end
        end
    elseif choice == 4 then
        for _, id in ipairs(turtleIds) do
            if turtles[id].status.phase == "paused" then startJob(id, "resume", nil, "continue") end
        end
    elseif choice == 5 then
        for _, id in ipairs(logIds) do startJob(id, "log", nil, "log") end
    elseif choice == 6 then
        for id in pairs(displays) do startJob(id, "reboot") end
    elseif choice == 7 then
        collectDiag()
    elseif choice == 8 then
        messageView()
    end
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
    REACTOR_PROTOCOL = groupProtocol(REACTOR_BASE)
    DISPLAY_PROTOCOL = groupProtocol(DISPLAY_BASE)
    ME_PROTOCOL = groupProtocol(ME_BASE)
    FUSION_PROTOCOL = groupProtocol(FUSION_BASE)
    MATRIX_PROTOCOL = groupProtocol(MATRIX_BASE)
    for id in pairs(fusions) do fusions[id] = nil end
    for id in pairs(matrices) do matrices[id] = nil end
    for id in pairs(turtles) do turtles[id] = nil end
    for id in pairs(reactors) do reactors[id] = nil end
    for id in pairs(displays) do displays[id] = nil end
    for id in pairs(storages) do storages[id] = nil end
    ensureTimer()
end

function messageView()
    local offset = 0
    while true do
        local lines = {}
        for _, message in ipairs(messages) do
            for i, line in ipairs(wrap(message.time .. " " .. message.text, w)) do
                lines[#lines + 1] = { line, message.ok and (i == 1 and colors.lime or colors.white) or colors.red }
            end
        end
        clear()
        header("Messages", tostring(#messages))
        if #lines == 0 then writeAt(1, 3, "No results yet.", colors.lightGray) end
        local rows = h - 2
        offset = math.max(0, math.min(offset, #lines - rows))
        for i = 1, rows do
            local line = lines[offset + i]
            if line then writeAt(1, 1 + i, line[1], line[2]) end
        end
        writeAt(1, h, "Up/Down scroll  Bksp back", colors.lightGray)
        ensureTimer()
        local event, a, b, c = os.pullEvent()
        if event == "key" then
            if a == keys.up then
                offset = offset - 1
            elseif a == keys.down then
                offset = offset + 1
            elseif a == keys.backspace or a == keys.m or a == keys.q then
                return
            end
        elseif event == "mouse_scroll" then
            offset = offset + a
        else
            handleEvent(event, a, b, c)
        end
    end
end

local function displayState(entry)
    local quiet = os.clock() - entry.seen
    if quiet > DISPLAY_OFFLINE then return ("no signal %dm"):format(math.floor(quiet / 60)), colors.gray end
    return "display", colors.lightBlue
end

local function drawDisplayRow(id, row, bg, selectedRow)
    local entry = displays[id]
    local status = entry.status
    local state, color = displayState(entry)
    local name = nameOf(id) .. (outdated(status) and "*" or "")
    writeAt(1, row, name:sub(1, w - #state - 1), selectedRow and accentFg or colors.white, bg)
    writeAt(w - #state + 1, row, state, selectedRow and accentFg or color, bg)
    local program = PROGRAM_NAMES[status.program] or tostring(status.program)
    if status.view then program = program .. ": " .. (VIEW_LABELS[status.view] or tostring(status.view)) end
    local detail = (" %s v%s"):format(program, tostring(status.version))
    local job = activeJob(id)
    if job then detail = " " .. job.label .. "..." end
    writeAt(1, row + 1, detail, job and colors.yellow or (selectedRow and accentFg or colors.lightGray), bg)
end

local function displayMenu(id)
    local function info()
        local entry = displays[id]
        if not entry then return { "unknown display" } end
        local status = entry.status
        local state, color = displayState(entry)
        local lines = {
            { state, color },
            { (PROGRAM_NAMES[status.program] or tostring(status.program)) .. (status.view and (": " .. (VIEW_LABELS[status.view] or tostring(status.view))) or "") },
            { ("v%s%s"):format(tostring(status.version), outdated(status) and " (outdated)" or ""), outdated(status) and colors.orange or nil },
        }
        local job = activeJob(id)
        if job then
            lines[#lines + 1] = { ("%s: %s %ds"):format(job.label, job.state, math.floor(os.clock() - job.started)), colors.yellow }
        elseif results[id] and os.clock() - results[id].t < 120 then
            lines[#lines + 1] = { results[id].text, results[id].ok and colors.lime or colors.red }
        end
        return lines
    end
    while true do
        local actions
        local function options()
            local status = displays[id] and displays[id].status or {}
            actions = {
                { outdated(status) and ("Update to v" .. version) or "Update", simple("update"), outdated(status) and colors.orange or nil },
                { "Reboot", simple("reboot") },
                { "Rename", rename },
            }
            if status.program == "display" then
                table.insert(actions, 1, { "Show", function(target)
                    local options = { "Turtles", "Power", "ME" }
                    local keys = { "turtles", "fission", "me" }
                    local picked = choose("Show on " .. nameOf(target), options)
                    if picked then startJob(target, "view", { value = keys[picked] }, "show " .. keys[picked]) end
                end })
            end
            local list = {}
            for _, action in ipairs(actions) do list[#list + 1] = { action[1], action[3] } end
            return list
        end
        local choice = choose(nameOf(id), options, info)
        if not choice then return end
        if actions[choice] then actions[choice][2](id) end
    end
end

local function ratio(used, total)
    if type(used) ~= "number" or type(total) ~= "number" or total <= 0 then return nil end
    return used / total
end

local function lowItems(status)
    local low = 0
    for _, item in ipairs(type(status.items) == "table" and status.items or {}) do
        if item.min and type(item.amount) == "number" and item.amount < item.min then low = low + 1 end
    end
    return low
end

local function meState(entry)
    local quiet = os.clock() - entry.seen
    if quiet > ME_OFFLINE then return ("no signal %dm"):format(math.floor(quiet / 60)), colors.gray end
    local status = entry.status
    if not status.found then return "no bridge", colors.red end
    if not status.online then return "ME offline", colors.red end
    if lowItems(status) > 0 then return "low stock", colors.orange end
    return "online", colors.lime
end

local function drawMeRow(id, row, bg, selectedRow)
    local entry = storages[id]
    local status = entry.status
    local storage = status.storage or {}
    local state, color = meState(entry)
    local name = nameOf(id) .. (outdated(status) and "*" or "")
    writeAt(1, row, name:sub(1, w - #state - 1), selectedRow and accentFg or colors.white, bg)
    writeAt(w - #state + 1, row, state, selectedRow and accentFg or color, bg)
    local detail = (" Items %s E %s"):format(pct(ratio(storage.itemsUsed, storage.itemsTotal)), pct(ratio(storage.energy, storage.energyMax)))
    if storage.cpus then detail = detail .. (" CPU %d/%d"):format(storage.cpusBusy or 0, storage.cpus) end
    local job = activeJob(id)
    if job then detail = " " .. job.label .. "..." end
    writeAt(1, row + 1, detail, job and colors.yellow or (selectedRow and accentFg or colors.lightGray), bg)
end

local function meIds()
    local ids = {}
    for id in pairs(storages) do ids[#ids + 1] = id end
    for id in pairs(matrices) do ids[#ids + 1] = id end
    table.sort(ids, function(x, y) return nameOf(x) < nameOf(y) end)
    return ids
end

local function matrixState(entry)
    local quiet = os.clock() - entry.seen
    if quiet > ME_OFFLINE then return ("no signal %dm"):format(math.floor(quiet / 60)), colors.gray end
    local status = entry.status
    local m = status.matrix or {}
    if not m.online then return "not found", colors.gray end
    return pct(m.energy), status.stateColor or colors.white
end

local function drawMatrixRow(id, row, bg, selectedRow)
    local entry = matrices[id]
    local status = entry.status
    local m = status.matrix or {}
    local state, color = matrixState(entry)
    local name = nameOf(id) .. (outdated(status) and "*" or "")
    writeAt(1, row, name:sub(1, w - #state - 1), selectedRow and accentFg or colors.white, bg)
    writeAt(w - #state + 1, row, state, selectedRow and accentFg or color, bg)
    local detail = (" In %s Out %s"):format(short(m.input), short(m.output))
    local job = activeJob(id)
    if job then detail = " " .. job.label .. "..." end
    writeAt(1, row + 1, detail, job and colors.yellow or (selectedRow and accentFg or colors.lightGray), bg)
end

local function rowText(label, value)
    label, value = tostring(label), tostring(value)
    local room = w - 3 - #value
    if #label > room then label = label:sub(1, math.max(1, room - 2)) .. ".." end
    return label .. string.rep(" ", math.max(1, w - 2 - #label - #value)) .. value
end

local function amountText(item)
    local text = short(item.amount)
    if item.min then text = text .. "/" .. short(item.min) end
    return text
end

local function rateText(rate)
    if type(rate) ~= "number" then return "rate after 2 min" end
    rate = math.floor(rate + 0.5)
    return ("%s%s per hour"):format(rate >= 0 and "+" or "", short(rate))
end

local function trackedItem(id, name)
    local entry = storages[id]
    for _, item in ipairs(entry and type(entry.status.items) == "table" and entry.status.items or {}) do
        if item.name == name then return item end
    end
    return nil
end

local function jobLine(id, lines)
    local job = activeJob(id)
    if job then
        lines[#lines + 1] = { ("%s: %s %ds"):format(job.label, job.state, math.floor(os.clock() - job.started)), colors.yellow }
    elseif results[id] and os.clock() - results[id].t < 120 then
        for _, line in ipairs(wrap(results[id].text, w)) do lines[#lines + 1] = { line, results[id].ok and colors.lime or colors.red } end
    end
    return lines
end

local function itemMenu(id, name, found)
    local display = (found and found.display) or name
    local function current() return trackedItem(id, name) or found or { name = name } end
    local function info()
        local item = current()
        local lines = { { name, colors.gray } }
        lines[#lines + 1] = { "Stored " .. short(item.amount) .. (item.craftable and " (craftable)" or "") }
        if item.watch then lines[#lines + 1] = { rateText(item.rate), (item.rate or 0) < 0 and colors.orange or colors.lightGray } end
        if item.min then
            local low = type(item.amount) == "number" and item.amount < item.min
            lines[#lines + 1] = { ("Keep %s%s"):format(short(item.min), item.batch and (", batch " .. item.batch) or ""), low and colors.orange or colors.lime }
        end
        if item.crafting and not item.note then lines[#lines + 1] = { "crafting", colors.yellow } end
        if item.note then
            for _, line in ipairs(wrap(item.note, w)) do lines[#lines + 1] = { line, colors.lightGray } end
        end
        return jobLine(id, lines)
    end
    while true do
        local actions
        local function options()
            local item = current()
            actions = {
                { item.watch and "Stop watching" or "Watch", function()
                    startJob(id, item.watch and "unwatch" or "watch", { name = name, display = display }, (item.watch and "unwatch " or "watch ") .. display)
                end },
                { item.min and ("Keep in stock: " .. short(item.min)) or "Keep in stock", function()
                    local text = ask("Keep in stock", "minimum, 0 = off, batch size optional: 500 64")
                    local min, batch = tostring(text or ""):match("^%s*(%d+)%s*(%d*)")
                    if not min then return end
                    startJob(id, "stock", { name = name, min = tonumber(min), batch = tonumber(batch), display = display }, "stock " .. display .. " " .. min)
                end },
                { "Craft now", function()
                    local count = tonumber(ask("Craft " .. display, "amount"))
                    if not count then return end
                    startJob(id, "craft", { name = name, count = count }, "craft " .. short(count) .. " " .. display)
                end },
            }
            local list = {}
            for _, action in ipairs(actions) do list[#list + 1] = { action[1] } end
            return list
        end
        local choice = choose(display, options, info)
        if not choice then return end
        if actions[choice] then actions[choice][2]() end
    end
end

local function findItem(id)
    local query = ask("Find item", "part of the name")
    if not query or query == "" then return end
    local request = startJob(id, "find", { value = query }, "find " .. query)
    request.silent = true
    local job = waitJob(request, "Searching")
    if not job then return end
    local data = job.data
    if job.state ~= "done" or type(data) ~= "table" or type(data.results) ~= "table" then return notify("Failed: " .. tostring(job.result)) end
    local list = data.results
    if #list == 0 then return notify("Nothing found for " .. query .. ".") end
    local options = {}
    for i, item in ipairs(list) do
        options[i] = { rowText(item.display, short(item.amount) .. (item.craftable and "+" or "")), item.amount == 0 and colors.lightGray or nil }
    end
    local total = tonumber(data.total) or #list
    local info = { (total > #list and ("%d found, first %d"):format(total, #list) or ("%d found"):format(total)) .. ", + craftable" }
    while true do
        local choice = choose("Find: " .. query, options, info)
        if not choice then return end
        itemMenu(id, list[choice].name, list[choice])
    end
end

local function meChest(id)
    local status = storages[id] and storages[id].status or {}
    local chest = type(status.chest) == "table" and status.chest or {}
    local info = {}
    for _, line in ipairs(wrap(chest.name and (chest.mode == "side" and (chest.name .. " of the bridge") or chest.name) or chest.note or "no chest", w)) do info[#info + 1] = { line, chest.name and colors.lime or colors.gray } end
    local choice = choose("Turtle chest", {
        "Pick chest",
        ("Fuel to keep: %s"):format(short(chest.keep)),
        "Fuel item",
        "Turn off",
    }, info)
    if choice == 1 then
        local value = ask("Chest", "side of the bridge (up, down, north, south, east, west) or peripheral name, empty = automatic")
        if value then startJob(id, "chest", { value = value }, "chest " .. (value == "" and "auto" or value)) end
    elseif choice == 2 then
        local keep = tonumber(ask("Fuel to keep", "items, 0 = none"))
        if keep then startJob(id, "fuel", { keep = keep }, "fuel keep " .. keep) end
    elseif choice == 3 then
        local item = ask("Fuel item", "e.g. coal or minecraft:charcoal")
        if item and item ~= "" then startJob(id, "fuel", { item = item, keep = chest.keep or 128 }, "fuel " .. item) end
    elseif choice == 4 then
        startJob(id, "chest", { value = "off" }, "chest off")
    end
end

local function meMenu(id)
    local function info()
        local entry = storages[id]
        if not entry then return { "unknown ME bridge" } end
        local status = entry.status
        local storage = status.storage or {}
        local state, color = meState(entry)
        local lines = { { state, color } }
        if status.online then
            lines[#lines + 1] = { ("Energy %s/%s AE"):format(short(storage.energy), short(storage.energyMax)) }
            lines[#lines + 1] = { ("In %s Use %s AE/t"):format(short(storage.energyIn), short(storage.energyUse)) }
            lines[#lines + 1] = { ("Items %s Fl %s Ch %s"):format(pct(ratio(storage.itemsUsed, storage.itemsTotal)), pct(ratio(storage.fluidsUsed, storage.fluidsTotal)), pct(ratio(storage.chemUsed, storage.chemTotal))) }
            if storage.cpus then lines[#lines + 1] = { ("CPUs %d busy of %d"):format(storage.cpusBusy or 0, storage.cpus), storage.cpus == 0 and colors.orange or nil } end
            local chest = type(status.chest) == "table" and status.chest or {}
            if chest.name then
                local where = chest.size and (" " .. tostring(chest.used or "?") .. "/" .. tostring(chest.size)) or ""
                lines[#lines + 1] = { ("Chest%s fuel %s/%s"):format(where, short(chest.fuel), short(chest.keep)), chest.err and colors.orange or nil }
                lines[#lines + 1] = { "Imported " .. short(chest.imported) .. " items", colors.lightGray }
                if chest.err then
                    for _, line in ipairs(wrap(chest.err, w)) do lines[#lines + 1] = { line, colors.orange } end
                end
            end
        end
        if outdated(status) then lines[#lines + 1] = { ("v%s (outdated)"):format(tostring(status.version)), colors.orange } end
        return jobLine(id, lines)
    end
    while true do
        local actions
        local function options()
            local status = storages[id] and storages[id].status or {}
            actions = { { "Find item", function() findItem(id) end, colors.lime } }
            for _, item in ipairs(type(status.items) == "table" and status.items or {}) do
                local low = item.min and type(item.amount) == "number" and item.amount < item.min
                local color = low and colors.orange or (item.crafting and colors.yellow or nil)
                actions[#actions + 1] = { rowText(item.display, amountText(item)), function() itemMenu(id, item.name, item) end, color }
            end
            actions[#actions + 1] = { "Turtle chest", function() meChest(id) end }
            actions[#actions + 1] = { "Events", function() reactorEvents(id) end }
            actions[#actions + 1] = { "Upload log", function() startJob(id, "log", nil, "log") end }
            actions[#actions + 1] = { "Rename", function() rename(id) end }
            actions[#actions + 1] = { outdated(status) and ("Update to v" .. version) or "Update", function() startJob(id, "update") end, outdated(status) and colors.orange or nil }
            actions[#actions + 1] = { "Reboot", function() startJob(id, "reboot") end }
            local list = {}
            for _, action in ipairs(actions) do list[#list + 1] = { action[1], action[3] } end
            return list
        end
        local choice = choose(nameOf(id), options, info)
        if not choice then return end
        if actions[choice] then actions[choice][2]() end
    end
end

local function matrixMenu(id)
    local function info()
        local entry = matrices[id]
        if not entry then return { "unknown matrix" } end
        local status = entry.status
        local m = status.matrix or {}
        local quiet = os.clock() - entry.seen > ME_OFFLINE
        local lines = { { quiet and "no signal" or tostring(status.state or "?"), quiet and colors.gray or (status.stateColor or colors.white) } }
        if m.online then
            lines[#lines + 1] = { ("Stored %s of %s FE"):format(short(m.stored), short(m.capacity)) }
            lines[#lines + 1] = { ("In %s Out %s FE/t"):format(short(m.input), short(m.output)) }
            local net = m.net or ((m.input or 0) - (m.output or 0))
            lines[#lines + 1] = { ("Net %s%s FE/t"):format(net >= 0 and "+" or "", short(net)), net >= 0 and colors.lime or colors.orange }
            lines[#lines + 1] = { ("%s cells %s providers"):format(tostring(m.cells), tostring(m.providers)), colors.lightGray }
        elseif status.detail then
            for _, line in ipairs(wrap(status.detail, w)) do lines[#lines + 1] = { line, colors.lightGray } end
        end
        if outdated(status) then lines[#lines + 1] = { ("v%s (outdated)"):format(tostring(status.version)), colors.orange } end
        return jobLine(id, lines)
    end
    while true do
        local actions
        local function options()
            local status = matrices[id] and matrices[id].status or {}
            actions = {
                { ("Warn below: %s"):format(pct(status.lowWarn)), function()
                    local value = tonumber(ask("Warn below", "percent, e.g. 10"))
                    if value then startJob(id, "set", { key = "lowWarn", value = value }, "warn below " .. value .. "%") end
                end },
                { "Events", function() reactorEvents(id) end },
                { "Upload log", function() startJob(id, "log", nil, "log") end },
                { "Rename", function() rename(id) end },
                { outdated(status) and ("Update to v" .. version) or "Update", function() startJob(id, "update") end, outdated(status) and colors.orange or nil },
                { "Reboot", function() startJob(id, "reboot") end },
            }
            local list = {}
            for _, action in ipairs(actions) do list[#list + 1] = { action[1], action[3] } end
            return list
        end
        local choice = choose(nameOf(id), options, info)
        if not choice then return end
        if actions[choice] then actions[choice][2]() end
    end
end

local function deviceInfo(id)
    if reactors[id] then return "fission", reactors[id], reactorState(reactors[id]) end
    if fusions[id] then return "fusion", fusions[id], fusionState(fusions[id]) end
    if storages[id] then return "mebridge", storages[id], meState(storages[id]) end
    if matrices[id] then return "matrix", matrices[id], matrixState(matrices[id]) end
    if displays[id] then return "display", displays[id], displayState(displays[id]) end
    return "turtle", turtles[id], stateOf(turtles[id])
end

local function finished(job)
    return job.state == "done" or job.state == "failed"
end

function collectDiag()
    if not (config and type(config.diagText) == "function" and type(config.pasteText) == "function") then return notify("Update the remote first (U).") end
    local ids = {}
    for _, group in ipairs({ reactors, fusions, storages, matrices, turtles, displays }) do
        local list = {}
        for id in pairs(group) do list[#list + 1] = id end
        table.sort(list, function(x, y) return nameOf(x) < nameOf(y) end)
        for _, id in ipairs(list) do ids[#ids + 1] = id end
    end
    if #ids == 0 then return notify("Nothing found yet.") end
    local pending = {}
    for _, id in ipairs(ids) do
        pending[id] = startJob(id, "diag", nil, "diagnostics")
        pending[id].silent = true
    end
    local started = os.clock()
    while true do
        local answered = 0
        for _, id in ipairs(ids) do
            if finished(pending[id]) then answered = answered + 1 end
        end
        if answered == #ids then break end
        clear()
        header("Diagnostics")
        writeAt(1, 3, ("%d of %d answered, %ds"):format(answered, #ids, math.floor(os.clock() - started)))
        writeAt(1, 4, "Mining turtles answer at", colors.lightGray)
        writeAt(1, 5, "their next check-in.", colors.lightGray)
        local y = 7
        for _, id in ipairs(ids) do
            if not finished(pending[id]) and y < h then
                writeAt(1, y, "waiting for " .. nameOf(id), colors.yellow)
                y = y + 1
            end
        end
        writeAt(1, h, "Bksp: upload what is there", colors.lightGray)
        ensureTimer()
        local event, a, b, c = os.pullEvent()
        if event == "key" and a == keys.backspace then break end
        handleEvent(event, a, b, c)
    end
    clear()
    header("Diagnostics")
    writeAt(1, 3, "Uploading to pastebin...")
    local parts = {}
    parts[1] = config.diagText("remote", {
        { "devices", function()
            local lines = {}
            for _, id in ipairs(ids) do
                local kind, entry, state = deviceInfo(id)
                local job = pending[id]
                lines[#lines + 1] = ("%s #%d %s v%s: %s, last status %ds ago, diagnostics %s"):format(kind, id, nameOf(id), tostring(entry.status.version),
                    tostring(state), math.floor(os.clock() - entry.seen), finished(job) and (job.state .. " " .. tostring(job.result)) or "no answer yet")
            end
            return lines
        end },
        { "remote messages (newest first)", function()
            local lines = {}
            for _, message in ipairs(messages) do lines[#lines + 1] = message.time .. " " .. (message.ok and "" or "FAILED ") .. message.text end
            return lines
        end },
    })
    for _, id in ipairs(ids) do
        local job = pending[id]
        local data = job.data
        if job.state == "done" and type(data) == "table" and type(data.text) == "string" then
            parts[#parts + 1] = data.text
        else
            local kind, entry = deviceInfo(id)
            parts[#parts + 1] = ("===== %s %s #%d: no diagnostics (%s) =====\nlast status %s"):format(kind, nameOf(id), id,
                tostring(job.result or job.state), config.serialize(entry.status))
        end
    end
    local ok, code = config.pasteText(table.concat(parts, "\n\n"), "diag")
    local text = ok and ("Diagnostics uploaded, pastebin code " .. code) or ("Diagnostics failed: " .. tostring(code))
    table.insert(messages, 1, { ok = ok, text = text, time = (config and type(config.date) == "function") and config.date("%H:%M") or os.date("%H:%M") })
    while #messages > 40 do table.remove(messages) end
    notify(text)
end

local function openDevice(id)
    if reactors[id] then
        reactorMenu(id)
    elseif fusions[id] then
        fusionMenu(id)
    elseif displays[id] then
        displayMenu(id)
    elseif storages[id] then
        meMenu(id)
    elseif matrices[id] then
        matrixMenu(id)
    else
        turtleMenu(id)
    end
end

local function drawReactorRow(id, row, bg, selectedRow)
    local entry = reactors[id]
    local status = entry.status
    local reactor, turbine = status.reactor or {}, status.turbine or {}
    local state, color = reactorState(entry)
    local name = nameOf(id) .. (outdated(status) and "*" or "")
    writeAt(1, row, name:sub(1, w - #state - 1), selectedRow and accentFg or colors.white, bg)
    writeAt(w - #state + 1, row, state, selectedRow and accentFg or color, bg)
    local detail = (" %sK B%s E%s %s/%s"):format(short(reactor.temp), short(reactor.actual), pct(turbine.energy), short(turbine.production), short(turbine.usage))
    local job = activeJob(id)
    if job then detail = " " .. job.label .. "..." end
    writeAt(1, row + 1, detail, job and colors.yellow or (selectedRow and accentFg or colors.lightGray), bg)
end

local function drawFusionRow(id, row, bg, selectedRow)
    local entry = fusions[id]
    local status = entry.status
    local fusion = status.fusion or {}
    local state, color = fusionState(entry)
    local name = nameOf(id) .. (outdated(status) and "*" or "")
    writeAt(1, row, name:sub(1, w - #state - 1), selectedRow and accentFg or colors.white, bg)
    writeAt(w - #state + 1, row, state, selectedRow and accentFg or color, bg)
    local detail = (" %sK I%s DT%s %s"):format(short(fusion.plasma), short(fusion.injection), pct(fusion.dtFuel), short(fusionPower(status)))
    local job = activeJob(id)
    if job then detail = " " .. job.label .. "..." end
    writeAt(1, row + 1, detail, job and colors.yellow or (selectedRow and accentFg or colors.lightGray), bg)
end

local function reactorIds()
    local ids = {}
    for id in pairs(reactors) do ids[#ids + 1] = id end
    for id in pairs(fusions) do ids[#ids + 1] = id end
    table.sort(ids, function(x, y) return nameOf(x) < nameOf(y) end)
    return ids
end

local function displayIds()
    local ids = {}
    for id in pairs(displays) do ids[#ids + 1] = id end
    table.sort(ids, function(x, y) return nameOf(x) < nameOf(y) end)
    return ids
end

local RANK = { [colors.red] = 1, [colors.orange] = 2, [colors.yellow] = 3, [colors.gray] = 4 }

local function countText(ids, stateFn)
    local counts, order = {}, {}
    for _, id in ipairs(ids) do
        local label, color = stateFn(id)
        label = tostring(label):gsub(" %d+m$", ""):gsub(" %(saved%)", "")
        if not counts[label] then
            counts[label] = 0
            order[#order + 1] = { label = label, color = color }
        end
        counts[label] = counts[label] + 1
    end
    table.sort(order, function(x, y)
        local rx, ry = RANK[x.color] or 9, RANK[y.color] or 9
        if rx ~= ry then return rx < ry end
        return counts[x.label] > counts[y.label]
    end)
    local parts = {}
    for _, item in ipairs(order) do parts[#parts + 1] = counts[item.label] .. " " .. item.label end
    return table.concat(parts, ", "), order[1] and order[1].color or colors.lightGray
end

local function versionText(ids, entries)
    local old = 0
    for _, id in ipairs(ids) do
        if outdated(entries[id].status) then old = old + 1 end
    end
    if old > 0 then return ("%d outdated, A to update"):format(old), colors.orange end
    return "all on v" .. version, colors.gray
end

local CATEGORIES = {
    {
        title = "Reactors", ids = reactorIds,
        state = function(id)
            if fusions[id] then return fusionState(fusions[id]) end
            return reactorState(reactors[id])
        end,
        extra = function(ids)
            local production, usage = 0, 0
            for _, id in ipairs(ids) do
                if fusions[id] then
                    production = production + (fusionPower(fusions[id].status) or 0)
                else
                    local turbine = reactors[id].status.turbine or {}
                    production = production + (turbine.production or 0)
                    usage = usage + (turbine.usage or 0)
                end
            end
            for _, entry in pairs(matrices) do
                local m = entry.status.matrix
                if m and m.online and os.clock() - entry.seen <= ME_OFFLINE then usage = m.output or usage end
            end
            local net = production - usage
            return ("%s/%s net %s%s FE/t"):format(short(production), short(usage), net >= 0 and "+" or "", short(net)),
                net >= 0 and colors.lime or colors.orange
        end,
    },
    {
        title = "Storage", ids = meIds,
        state = function(id)
            if matrices[id] then return matrixState(matrices[id]) end
            return meState(storages[id])
        end,
        extra = function(ids)
            for _, id in ipairs(ids) do
                local m = matrices[id] and matrices[id].status.matrix
                if m and m.online then return ("Battery %s  %s FE"):format(pct(m.energy), short(m.stored)), colors.lightGray end
            end
            local entry = storages[ids[1]]
            local storage = entry and entry.status.storage or {}
            if #ids == 1 then
                return ("Items %s  Energy %s"):format(pct(ratio(storage.itemsUsed, storage.itemsTotal)), pct(ratio(storage.energy, storage.energyMax))), colors.lightGray
            end
            return versionText(ids, storages)
        end,
    },
    {
        title = "Turtles", ids = sortedIds,
        state = function(id) return stateOf(turtles[id]) end,
        extra = function(ids) return versionText(ids, turtles) end,
    },
    {
        title = "Displays", ids = displayIds,
        state = function(id)
            local label, color = displayState(displays[id])
            if label == "display" then label = "online" end
            return label, color
        end,
        extra = function(ids) return versionText(ids, displays) end,
    },
}

local function titleText(base)
    local group = settings.get("strip.group")
    return ((group and group ~= "") and ("[" .. group .. "] ") or "") .. base
end

local function drawList(ids, selected, title)
    clear()
    header(titleText(title), "v" .. version)
    if #ids == 0 then
        writeAt(1, 3, "Nothing found yet.", colors.lightGray)
        writeAt(1, 4, "Searching...", colors.lightGray)
    end
    local toastRows = drawToast()
    local rows = math.floor((h - 2 - toastRows) / 2)
    local offset = math.max(0, math.min(selected - rows, #ids - rows))
    for i = offset + 1, math.min(#ids, offset + rows) do
        local id = ids[i]
        local row = 2 + (i - offset - 1) * 2
        local bg = i == selected and accentBg or colors.black
        for r = row, row + 1 do
            term.setCursorPos(1, r)
            term.setBackgroundColor(bg)
            term.clearLine()
        end
        if reactors[id] then
            drawReactorRow(id, row, bg, i == selected)
        elseif fusions[id] then
            drawFusionRow(id, row, bg, i == selected)
        elseif displays[id] then
            drawDisplayRow(id, row, bg, i == selected)
        elseif storages[id] then
            drawMeRow(id, row, bg, i == selected)
        elseif matrices[id] then
            drawMatrixRow(id, row, bg, i == selected)
        else
            local entry = turtles[id]
            local status = entry.status
            local state, color = stateOf(entry)
            local name = nameOf(id) .. (outdated(status) and "*" or "")
            writeAt(1, row, name:sub(1, w - #state - 1), i == selected and accentFg or colors.white, bg)
            writeAt(w - #state + 1, row, state, i == selected and accentFg or color, bg)
            local detail = (" Y%s F%s %s"):format(type(status.world) == "table" and status.world.y or "?", tostring(status.fuel),
                (status.targets or "") == "" and "all" or status.targets)
            local job = activeJob(id)
            if job then detail = " " .. job.label .. "..." end
            writeAt(1, row + 1, detail, job and colors.yellow or (i == selected and accentFg or colors.lightGray), bg)
        end
    end
    if toastRows == 0 then writeAt(1, h, "Enter open  Bksp back", colors.lightGray) end
    return rows, offset
end

local function categoryList(category)
    poll()
    local selected, selectedId = 1, nil
    while true do
        local ids = category.ids()
        for i, id in ipairs(ids) do
            if id == selectedId then selected = i end
        end
        if selected > #ids then selected = math.max(1, #ids) end
        selectedId = ids[selected]
        local rows, offset = drawList(ids, selected, ("%s (%d)"):format(category.title, #ids))
        ensureTimer()
        local event, a, b, c = os.pullEvent()
        if event == "key" then
            if a == keys.up and #ids > 0 then
                selected = selected == 1 and #ids or selected - 1
                selectedId = ids[selected]
            elseif a == keys.down and #ids > 0 then
                selected = selected % #ids + 1
                selectedId = ids[selected]
            elseif (a == keys.enter or a == keys.numPadEnter) and ids[selected] then
                openDevice(ids[selected])
            elseif a == keys.backspace or a == keys.q then
                return
            elseif a == keys.m then
                messageView()
            elseif a == keys.r then
                poll()
            end
        elseif event == "mouse_click" and c >= 2 then
            local index = offset + math.floor((c - 2) / 2) + 1
            if index <= math.min(#ids, offset + rows) and ids[index] then
                selected = index
                selectedId = ids[index]
                openDevice(ids[index])
            end
        else
            handleEvent(event, a, b, c)
        end
    end
end

local function drawHub(selected)
    clear()
    header(titleText("Control"), "v" .. version)
    local toastRows = drawToast()
    for i, category in ipairs(CATEGORIES) do
        local row = 2 + (i - 1) * 3
        if row + 2 > h - math.max(1, toastRows) then break end
        local isSelected = i == selected
        local bg = isSelected and accentBg or colors.black
        for r = row, row + 2 do
            term.setCursorPos(1, r)
            term.setBackgroundColor(bg)
            term.clearLine()
        end
        local ids = category.ids()
        local count = tostring(#ids)
        writeAt(1, row, category.title, isSelected and accentFg or colors.white, bg)
        writeAt(w - #count + 1, row, count, isSelected and accentFg or colors.lightGray, bg)
        if #ids == 0 then
            writeAt(2, row + 1, "none found", isSelected and accentFg or colors.gray, bg)
        else
            local text, color = countText(ids, category.state)
            writeAt(2, row + 1, text, isSelected and accentFg or color, bg)
            local extra, extraColor = category.extra(ids)
            writeAt(2, row + 2, extra, isSelected and accentFg or extraColor, bg)
        end
    end
    if toastRows == 0 then writeAt(1, h, "A:all M:msg U:upd G Q", colors.lightGray) end
end

local function mainList()
    poll()
    ensureTimer()
    local selected = 1
    while true do
        drawHub(selected)
        local event, a, b, c = os.pullEvent()
        if event == "key" then
            if a == keys.up then
                selected = selected == 1 and #CATEGORIES or selected - 1
            elseif a == keys.down then
                selected = selected % #CATEGORIES + 1
            elseif a == keys.enter or a == keys.numPadEnter then
                categoryList(CATEGORIES[selected])
            elseif a == keys.a then
                allMenu()
            elseif a == keys.m then
                messageView()
            elseif a == keys.r then
                poll()
            elseif a == keys.u then
                local updated, info = updateRemote(true)
                notify(updated == nil and ("Update failed: " .. tostring(info)) or ("Remote v" .. version .. " is up to date"))
            elseif a == keys.g then
                changeGroup(false)
                poll()
            elseif a == keys.q then
                clear()
                return
            end
        elseif event == "mouse_click" and c >= 2 then
            local index = math.floor((c - 2) / 3) + 1
            if CATEGORIES[index] then
                selected = index
                categoryList(CATEGORIES[index])
            end
        else
            handleEvent(event, a, b, c)
        end
        ensureTimer()
    end
end

if settings.get("strip.group") == nil then changeGroup(true) end
mainList()
