local config = {}

config.version = "1.31.2"

config.defaults = {
    branches = 10,
    length = 8,
    spacing = 3,
    minFuel = 500,
    refuelTarget = 10000,
    chestSlot = 16,
    modemSlot = 15,
    pickaxeSide = "right",
    commInterval = 8,
    listenTime = 1,
    dropTrash = true,
    veinMine = true,
    veinLimit = 32,
    geoScan = true,
    scannerSlot = 14,
    scanRadius = 8,
    scanInterval = 16,
    scanBudget = 512,
    geoLength = 256,
    pattern = "line",
    remoteIdle = true,
    yRange = 8,
    fuelFromChest = true,
    targets = "",
}

config.chestItem = "enderstorage:ender_chest"
config.scannerItem = "advancedperipherals:geo_scanner"
config.protocol = "stripminer"

config.trash = {
    ["minecraft:cobblestone"] = true,
    ["minecraft:cobbled_deepslate"] = true,
    ["minecraft:stone"] = true,
    ["minecraft:deepslate"] = true,
    ["minecraft:dirt"] = true,
    ["minecraft:gravel"] = true,
    ["minecraft:tuff"] = true,
    ["minecraft:andesite"] = true,
    ["minecraft:diorite"] = true,
    ["minecraft:granite"] = true,
    ["minecraft:calcite"] = true,
    ["minecraft:netherrack"] = true,
    ["minecraft:end_stone"] = true,
}

config.extraOres = {
    ["minecraft:ancient_debris"] = true,
}

config.fuelItems = {
    ["minecraft:coal"] = true,
    ["minecraft:charcoal"] = true,
    ["minecraft:coal_block"] = true,
    ["minecraft:blaze_rod"] = true,
    ["minecraft:dried_kelp_block"] = true,
    ["minecraft:lava_bucket"] = true,
}

config.preferredFuel = {
    ["minecraft:coal"] = true,
    ["minecraft:charcoal"] = true,
    ["minecraft:coal_block"] = true,
}

local RAW = "https://raw.githubusercontent.com/tobfal/cc-control/"
local API = "https://api.github.com/repos/tobfal/cc-control/commits/main"

config.repo = RAW .. "main/"

config.files = {
    "startup.lua",
    "config.lua",
    "update.lua",
    "menu.lua",
    "strip.lua",
    "comms.lua",
    "slots.lua",
    "nav.lua",
    "tools.lua",
    "log.lua",
    "diag.lua",
    "idle.lua",
    "pos.lua",
}

config.programs = {
    remote = { "config.lua", "remote.lua" },
    dashboard = { "config.lua", "display.lua", "dashboard.lua", "reactordisplay.lua", "medisplay.lua" },
    reactor = { "config.lua", "fission.lua", "reactor.lua" },
    fission = { "config.lua", "fission.lua" },
    fusion = { "config.lua", "fusion.lua" },
    matrix = { "config.lua", "matrix.lua" },
    reactordisplay = { "config.lua", "display.lua", "dashboard.lua", "reactordisplay.lua", "medisplay.lua" },
    mebridge = { "config.lua", "mebridge.lua" },
    medisplay = { "config.lua", "display.lua", "dashboard.lua", "reactordisplay.lua", "medisplay.lua" },
    gateway = { "config.lua", "gateway.lua" },
    display = { "config.lua", "display.lua", "dashboard.lua", "reactordisplay.lua", "medisplay.lua" },
}

function config.fileList(program)
    if program == nil or program == "turtle" then return config.files end
    return config.programs[program]
end

local function fetch(url, headers)
    if not http then return nil, "http is disabled" end
    local ok, response, reason = pcall(http.get, url, headers)
    if not ok then return nil, tostring(response) end
    if not response then return nil, reason or "no response" end
    local body = response.readAll() or ""
    response.close()
    return (body:gsub("\r\n", "\n"))
end

local function cacheBuster()
    return "?t=" .. tostring(os.epoch("utc"))
end

function config.latestVersion()
    local body, err = fetch(RAW .. "main/config.lua" .. cacheBuster())
    if not body then return nil, err end
    local version = body:match('config%.version%s*=%s*"([^"]+)"')
    if not version then return nil, "no version in config.lua" end
    return version
end

local function latestSha()
    local body = fetch(API, { ["Accept"] = "application/vnd.github.sha", ["User-Agent"] = "cc-control" })
    local sha = body and body:match("^%x+")
    if sha and #sha >= 7 then return sha end
    return nil
end

local function readLocal(path)
    if not fs.exists(path) then return nil end
    local file = fs.open(path, "r")
    if not file then return nil end
    local content = file.readAll()
    file.close()
    return content
end

local function olderVersion(a, b)
    local pa, pb = {}, {}
    for part in tostring(a):gmatch("%d+") do pa[#pa + 1] = tonumber(part) end
    for part in tostring(b):gmatch("%d+") do pb[#pb + 1] = tonumber(part) end
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i] or 0, pb[i] or 0
        if x ~= y then return x < y end
    end
    return false
end

function config.update(program, force)
    local latest, err = config.latestVersion()
    if not latest and not force then return nil, err end
    if latest == config.version and not force then return {}, latest end
    local sha = latestSha()
    local base = RAW .. (sha or "main") .. "/"
    local suffix = sha and "" or cacheBuster()
    local bodies, chunks = {}, {}
    local function download(path)
        if bodies[path] then return true end
        local body, why = fetch(base .. path .. suffix)
        if not body then return false, "download failed: " .. path .. " (" .. tostring(why) .. ")" end
        local chunk = load(body, "=" .. path)
        if not chunk then return false, "broken file: " .. path end
        bodies[path], chunks[path] = body, chunk
        return true
    end
    local ok, why = download("config.lua")
    if not ok then return nil, why end
    local loaded, fresh = pcall(chunks["config.lua"])
    if not loaded or type(fresh) ~= "table" then return nil, "broken file: config.lua" end
    if latest and not sha and olderVersion(fresh.version, latest) then
        return nil, ("GitHub sent config.lua %s instead of %s, try again in a few minutes"):format(tostring(fresh.version), latest)
    end
    local files = (type(fresh.fileList) == "function" and fresh.fileList(program)) or config.fileList(program)
    if type(files) ~= "table" then return nil, "unknown program " .. tostring(program) end
    for _, path in ipairs(files) do
        ok, why = download(path)
        if not ok then return nil, why end
    end
    local order = {}
    for _, path in ipairs(files) do
        if path ~= "config.lua" then order[#order + 1] = path end
    end
    order[#order + 1] = "config.lua"
    local changed = {}
    for _, path in ipairs(order) do
        if bodies[path] ~= readLocal("/" .. path) then
            local file = fs.open("/" .. path, "w")
            if not file then return nil, "cannot write " .. path end
            file.write(bodies[path])
            file.close()
            changed[#changed + 1] = path
        end
    end
    return changed, tostring(fresh.version)
end

function config.selfUpdate(program, force)
    local changed, info = config.update(program, force)
    if not changed then return nil, info end
    return #changed > 0, info
end

local function epochDay(year, month, day)
    if month <= 2 then year = year - 1 end
    local era = math.floor(year / 400)
    local yoe = year - era * 400
    local doy = math.floor((153 * (month + (month > 2 and -3 or 9)) + 2) / 5) + day - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

local function lastSundayAt1(year, month)
    local last = epochDay(year, month + 1, 1) - 1
    return (last - (last + 4) % 7) * 86400 + 3600
end

function config.zoneOffset(utc)
    utc = utc or math.floor(os.epoch("utc") / 1000)
    local zone = settings.get("time.zone")
    if type(zone) == "number" then return math.floor(zone * 3600) end
    local year = tonumber(os.date("!%Y", utc))
    if utc >= lastSundayAt1(year, 3) and utc < lastSundayAt1(year, 10) then return 7200 end
    return 3600
end

function config.localSeconds()
    local utc = math.floor(os.epoch("utc") / 1000)
    return utc + config.zoneOffset(utc)
end

function config.date(format)
    return os.date("!" .. format, config.localSeconds())
end

function config.serialize(value)
    local ok, text = pcall(textutils.serialize, value, { compact = true })
    if ok then return text end
    return tostring(value)
end

function config.fileTail(path, limit)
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

local function describePeripheral(name)
    local types = { peripheral.getType(name) }
    local text = name .. " = " .. table.concat(types, ",")
    local function has(kind)
        for _, value in ipairs(types) do
            if value == kind then return true end
        end
        return false
    end
    local ok, result = pcall(function()
        if has("monitor") then
            local w, h = peripheral.call(name, "getSize")
            local scale = peripheral.call(name, "getTextScale")
            local color = peripheral.call(name, "isColor")
            return (" (%dx%d chars at scale %s, %s)"):format(w, h, tostring(scale), color and "advanced" or "basic")
        elseif has("modem") then
            if peripheral.call(name, "isWireless") then return " (wireless or ender)" end
            local remote = peripheral.call(name, "getNamesRemote") or {}
            local parts = {}
            for _, other in ipairs(remote) do parts[#parts + 1] = other .. "=" .. table.concat({ peripheral.call(name, "getTypeRemote", other) }, ",") end
            table.sort(parts)
            return " (wired: " .. table.concat(parts, " ") .. ")"
        elseif has("inventory") then
            return (" (%d slots)"):format(peripheral.call(name, "size") or 0)
        end
        return ""
    end)
    return text .. (ok and result or (" (" .. tostring(result) .. ")"))
end

function config.diagText(program, sections)
    local out = {}
    local function add(line) out[#out + 1] = tostring(line) end
    local kind = turtle and "turtle" or (pocket and "pocket computer" or "computer")
    add(("===== %s %s #%d v%s ====="):format(program, tostring(os.getComputerLabel() or "-"), os.getComputerID(), tostring(config.version)))
    add(("%s, %s, %s, uptime %ds, day %d %s, real %s UTC"):format(kind, term.isColor() and "advanced" or "basic", tostring(_HOST),
        math.floor(os.clock()), os.day(), textutils.formatTime(os.time(), true), os.date("!%Y-%m-%d %H:%M:%S", math.floor(os.epoch("utc") / 1000))))
    add(("group %q, http %s, free disk %s bytes"):format(tostring(settings.get("strip.group") or ""), http and "on" or "off", tostring(fs.getFreeSpace("/"))))
    if turtle then
        local sides = {}
        for _, side in ipairs({ "left", "right" }) do
            local getter = side == "left" and turtle.getEquippedLeft or turtle.getEquippedRight
            if getter then
                local ok, item = pcall(getter)
                sides[#sides + 1] = side .. "=" .. ((ok and type(item) == "table") and tostring(item.name) or "-")
            end
        end
        if #sides > 0 then add("equipped " .. table.concat(sides, " ")) end
    end
    add("--- peripherals ---")
    local names = peripheral.getNames()
    table.sort(names)
    if #names == 0 then add("none") end
    for _, name in ipairs(names) do add(describePeripheral(name)) end
    local files = {}
    for _, name in ipairs(fs.list("/")) do
        if not fs.isDir(name) then files[#files + 1] = ("%s %d"):format(name, fs.getSize(name)) end
    end
    table.sort(files)
    add("files: " .. table.concat(files, ", "))
    for _, section in ipairs(sections or {}) do
        add("--- " .. tostring(section[1]) .. " ---")
        local body = section[2]
        if type(body) == "function" then
            local ok, value = pcall(body)
            body = ok and value or ("failed: " .. tostring(value))
        end
        if type(body) == "table" then body = table.concat(body, "\n") end
        add(body == nil and "-" or (tostring(body):gsub("\n$", "")))
    end
    return table.concat(out, "\n")
end

function config.pasteText(text, name)
    if not http then return false, "http is disabled" end
    local path = "/" .. (name or "paste") .. ".tmp"
    local file = fs.open(path, "w")
    if not file then return false, "cannot write " .. path end
    file.write(text)
    file.close()
    local printed = {}
    local function capture(...)
        local values = table.pack(...)
        for i = 1, values.n do printed[#printed + 1] = tostring(values[i]) end
    end
    local env = {
        print = capture, write = capture, printError = capture,
        shell = { resolve = function(value) return value end, getRunningProgram = function() return "pastebin" end },
    }
    os.run(env, "/rom/programs/http/pastebin.lua", "put", path)
    fs.delete(path)
    local output = table.concat(printed, " ")
    local code = output:match("pastebin%.com/(%w+)")
    if not code then return false, "upload failed: " .. output end
    return true, code
end

config.commonOres = {
    "osmium", "iron", "copper", "gold", "diamond", "redstone", "lapis", "emerald", "coal",
    "tin", "lead", "silver", "nickel", "zinc", "uranium", "aluminum", "platinum", "ancient_debris",
}

function config.oreBase(name)
    local base = tostring(name):match(":(.+)$") or tostring(name)
    base = base:gsub("_ore$", "")
    base = base:gsub("^ore_", "")
    for _, prefix in ipairs({ "deepslate_", "nether_", "end_", "stone_" }) do
        if base:sub(1, #prefix) == prefix then
            base = base:sub(#prefix + 1)
            break
        end
    end
    return base
end

function config.itemBase(name)
    local base = tostring(name):match(":(.+)$") or tostring(name)
    base = base:gsub("^raw_", "")
    return config.oreBase(base)
end

function config.values()
    local values = {}
    for key in pairs(config.defaults) do values[key] = config.get(key) end
    values.group = settings.get("strip.group") or ""
    return values
end

function config.targetSet(text)
    local set, any = {}, false
    for part in tostring(text or ""):gmatch("[^,%s]+") do
        set[part:lower()] = true
        any = true
    end
    return any and set or nil
end

function config.targetText(set)
    local list = {}
    for name in pairs(set or {}) do list[#list + 1] = name end
    table.sort(list)
    return table.concat(list, ",")
end

local SEEN_FILE = "/ores.dat"

function config.loadSeenOres()
    if not fs.exists(SEEN_FILE) then return {} end
    local file = fs.open(SEEN_FILE, "r")
    if not file then return {} end
    local data = textutils.unserialize(file.readAll())
    file.close()
    return type(data) == "table" and data or {}
end

function config.saveSeenOres(data)
    local file = fs.open(SEEN_FILE, "w")
    if not file then return end
    file.write(textutils.serialize(data, { compact = true }))
    file.close()
end

function config.pickOres(selected, seen, onEvent)
    selected = selected or {}
    seen = seen or {}
    local names, has = {}, {}
    local function add(name)
        if not has[name] then
            has[name] = true
            names[#names + 1] = name
        end
    end
    local picked = {}
    for name in pairs(selected) do picked[#picked + 1] = name end
    table.sort(picked)
    for _, name in ipairs(picked) do add(name) end
    local found = {}
    for name in pairs(seen) do found[#found + 1] = name end
    table.sort(found, function(a, b) return seen[a] > seen[b] end)
    for _, name in ipairs(found) do add(name) end
    for _, name in ipairs(config.commonOres) do add(name) end

    local w, h = term.getSize()
    local bg = term.isColor() and colors.blue or colors.white
    local fg = term.isColor() and colors.white or colors.black
    local cursor = 1
    while true do
        local count = #names + 1
        term.setBackgroundColor(colors.black)
        term.clear()
        term.setCursorPos(1, 1)
        term.setBackgroundColor(bg)
        term.setTextColor(fg)
        term.clearLine()
        local chosen = 0
        for _ in pairs(selected) do chosen = chosen + 1 end
        term.write((" Target ores (%s)"):format(chosen == 0 and "none = all" or tostring(chosen)))
        local rows = h - 2
        local offset = math.max(0, math.min(cursor - rows, count - rows))
        for i = offset + 1, math.min(count, offset + rows) do
            local y = 1 + i - offset
            local text
            if i > #names then
                text = "+ other ore..."
            else
                local name = names[i]
                text = ("[%s] %s"):format(selected[name] and "x" or " ", name)
                if seen[name] then text = text .. (" (%d)"):format(seen[name]) end
            end
            term.setCursorPos(1, y)
            if i == cursor then
                term.setBackgroundColor(bg)
                term.setTextColor(fg)
                term.clearLine()
            else
                term.setBackgroundColor(colors.black)
                term.setTextColor(colors.white)
            end
            term.write(text:sub(1, w))
        end
        term.setCursorPos(1, h)
        term.setBackgroundColor(colors.black)
        term.setTextColor(colors.lightGray)
        term.write(("Enter toggle S save C clear Bksp back"):sub(1, w))
        local event, a, b, c = os.pullEvent()
        if event == "key" then
            if a == keys.up then
                cursor = cursor == 1 and count or cursor - 1
            elseif a == keys.down then
                cursor = cursor % count + 1
            elseif a == keys.enter or a == keys.numPadEnter or a == keys.space then
                if cursor > #names then
                    term.setBackgroundColor(colors.black)
                    term.setTextColor(colors.white)
                    term.clear()
                    term.setCursorPos(1, 1)
                    print("Ore name, e.g. osmium or zinc:")
                    write("> ")
                    local name = config.targetSet(read())
                    for value in pairs(name or {}) do
                        add(value)
                        selected[value] = true
                    end
                else
                    local name = names[cursor]
                    selected[name] = not selected[name] or nil
                end
            elseif a == keys.s then
                return selected
            elseif a == keys.c then
                selected = {}
            elseif a == keys.backspace then
                return nil
            end
        elseif onEvent then
            onEvent(event, a, b, c)
        end
    end
end

local PREFIX = "strip."

function config.protocolName()
    local group = settings.get(PREFIX .. "group")
    if type(group) == "string" and group ~= "" then return config.protocol .. ":" .. group end
    return config.protocol
end

function config.get(key)
    return settings.get(PREFIX .. key, config.defaults[key])
end

function config.set(key, value)
    settings.set(PREFIX .. key, value)
    settings.save()
end

function config.reset()
    for key in pairs(config.defaults) do
        settings.unset(PREFIX .. key)
    end
    settings.save()
end

return config
