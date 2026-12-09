local timeOk, timeConfig = pcall(dofile, "/config.lua")
local function localDate(format)
    if timeOk and type(timeConfig) == "table" and type(timeConfig.date) == "function" then return timeConfig.date(format) end
    return os.date("!" .. format, math.floor(os.epoch("local") / 1000))
end
local BASE_PROTOCOL = "me"
local PREFIX = "me."
local STATUS_SECONDS = 5
local RESCAN_SECONDS = 5
local STORAGE_SECONDS = 5
local ITEM_SECONDS = 10
local STOCK_SECONDS = 30
local CHEST_SECONDS = 5
local TOP_SECONDS = 60
local TOP_COUNT = 15
local SIDES = { top = true, bottom = true, left = true, right = true, front = true, back = true }
local RATE_WINDOW = 3600
local RATE_POINT = 30
local RATE_MIN_SPAN = 120
local CRAFT_GRACE = 120
local REPEAT_LOG = 600
local MAX_EVENTS = 40
local SENT_EVENTS = 10
local MAX_RESULTS = 20
local LOG_FILE = "/me.log"
local LOG_LIMIT = 65536
local TERMINATED = "Terminated"

local version = "?"
do
    local ok, config = pcall(dofile, "/config.lua")
    if ok and type(config) == "table" then version = tostring(config.version) end
end

local function selfUpdate(force)
    local ok, config = pcall(dofile, "/config.lua")
    if not ok or type(config) ~= "table" or type(config.selfUpdate) ~= "function" then return nil, "config.lua missing or outdated" end
    return config.selfUpdate("mebridge", force)
end

local function protocol(base)
    base = base or BASE_PROTOCOL
    local group = settings.get("strip.group")
    if type(group) == "string" and group ~= "" then return base .. ":" .. group end
    return base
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

local function ratio(used, total)
    if type(used) ~= "number" or type(total) ~= "number" or total <= 0 then return nil end
    return used / total
end

local function pct(value)
    if type(value) ~= "number" then return "?" end
    return ("%d%%"):format(math.floor(value * 100 + 0.5))
end

local bridge, bridgeName
local lastScan = -100

local function findBridge()
    lastScan = os.clock()
    local best
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.hasType(name, "me_bridge") or peripheral.hasType(name, "meBridge") then
            if not best or (SIDES[best] and not SIDES[name]) then best = name end
        end
    end
    if best then
        if best ~= bridgeName then addEvent("ME bridge found on " .. best, colors.lime) end
        bridge, bridgeName = peripheral.wrap(best), best
        return
    end
    if bridge then addEvent("ME bridge lost", colors.red) end
    bridge, bridgeName = nil, nil
end

local function method(names)
    if not bridge then return nil end
    for _, name in ipairs(names) do
        if type(bridge[name]) == "function" then return bridge[name], name end
    end
    return nil
end

local function api(names, ...)
    if not bridge then return nil, "no ME bridge" end
    local fn = method(names)
    if not fn then return nil, "no method " .. names[1] end
    local result = table.pack(pcall(fn, ...))
    if not result[1] then return nil, tostring(result[2]) end
    if result[2] == nil and result[3] ~= nil then return nil, tostring(result[3]) end
    return result[2], result[3]
end

local function listCall(names)
    local value, err = api(names)
    if type(value) ~= "table" then value, err = api(names, {}) end
    if type(value) ~= "table" then return nil, err or "no list" end
    return value
end

local function amountOf(item)
    return tonumber(item.amount or item.count) or 0
end

local function displayOf(item)
    local text = tostring(item.displayName or item.name or "?")
    return (text:gsub("^%[(.*)%]$", "%1"))
end

local items = settings.get(PREFIX .. "items")
if type(items) ~= "table" then items = {} end

local function saveItems()
    settings.set(PREFIX .. "items", items)
    settings.save()
end

local state = { found = false, online = false, storage = {}, amounts = {}, crafting = {}, notes = {}, history = {} }

local function trimItem(name)
    local entry = items[name]
    if entry and not entry.watch and not (entry.min and entry.min > 0) then
        items[name] = nil
        state.history[name] = nil
        state.notes[name] = nil
    end
end

local function search(query)
    query = tostring(query or ""):lower()
    local list, err = listCall({ "getItems", "listItems" })
    if not list then return nil, err end
    local byName = {}
    local results = {}
    local function consider(item, craftable)
        if type(item) ~= "table" or type(item.name) ~= "string" then return end
        local display = displayOf(item)
        local existing = byName[item.name]
        if existing then
            if craftable then existing.craftable = true end
            return
        end
        if query ~= "" and not item.name:lower():find(query, 1, true) and not display:lower():find(query, 1, true) then return end
        local entry = { name = item.name, display = display, amount = craftable and 0 or amountOf(item), craftable = craftable or item.isCraftable == true }
        byName[item.name] = entry
        results[#results + 1] = entry
    end
    for _, item in ipairs(list) do consider(item, false) end
    local craftables = listCall({ "getCraftableItems", "listCraftableItems" })
    if craftables then
        for _, item in ipairs(craftables) do consider(item, true) end
    end
    table.sort(results, function(a, b)
        local ea, eb = a.name:lower() == query or a.display:lower() == query, b.name:lower() == query or b.display:lower() == query
        if ea ~= eb then return ea end
        if a.amount ~= b.amount then return a.amount > b.amount end
        return a.display < b.display
    end)
    return results
end

local function resolve(query)
    query = tostring(query or "")
    if query == "" then return nil, "item name expected" end
    if query:find(":", 1, true) then return query end
    local results, err = search(query)
    if not results then return nil, err end
    if #results == 0 then return nil, "no item matches " .. query end
    local lower = query:lower()
    if #results == 1 or results[1].display:lower() == lower then return results[1].name, results[1].display end
    local names = {}
    for i = 1, math.min(3, #results) do names[i] = results[i].display end
    return nil, ("%d matches (%s ...), be more exact"):format(#results, table.concat(names, ", "))
end

local function craft(name, count)
    local value, err = api({ "craftItem" }, { name = name, count = count })
    if value == nil or value == false then return false, err or "not possible" end
    return true
end

local function isCrafting(name)
    local value = api({ "isCrafting", "isItemCrafting" }, { name = name })
    if type(value) == "boolean" then return value end
    return nil
end

local function displayName(name)
    local entry = items[name]
    return (entry and entry.display) or name
end

local function noteFor(name, text, color)
    local note = state.notes[name]
    local changed = not note or note.text ~= text
    if changed or os.clock() - note.logged >= REPEAT_LOG then
        addEvent(displayName(name) .. ": " .. text, color)
        state.notes[name] = { text = text, logged = os.clock() }
    end
end

local CAPS = {}

CAPS[#CAPS + 1] = {
    key = "storage",
    interval = STORAGE_SECONDS,
    fields = {
        { "connected", { "isConnected" } },
        { "online", { "isOnline" } },
        { "energy", { "getStoredEnergy", "getEnergyStorage" } },
        { "energyMax", { "getEnergyCapacity", "getMaxEnergyStorage" } },
        { "energyUse", { "getEnergyUsage", "getAvgPowerUsage" } },
        { "energyIn", { "getAverageEnergyInput", "getAvgPowerInjection" } },
        { "itemsUsed", { "getUsedItemStorage" } },
        { "itemsTotal", { "getMaxItemStorage", "getTotalItemStorage" } },
        { "fluidsUsed", { "getUsedFluidStorage" } },
        { "fluidsTotal", { "getMaxFluidStorage", "getTotalFluidStorage" } },
        { "chemUsed", { "getUsedChemicalStorage" } },
        { "chemTotal", { "getMaxChemicalStorage", "getTotalChemicalStorage" } },
        { "extItemsUsed", { "getUsedExternalItemStorage" } },
        { "extItemsTotal", { "getMaxExternalItemStorage" } },
        { "cpuList", { "getCraftingCPUs" } },
    },
    run = function(self)
        local values = {}
        local tasks = {}
        for i, field in ipairs(self.fields) do
            tasks[i] = function() values[field[1]] = api(field[2]) end
        end
        parallel.waitForAll(table.unpack(tasks))
        if type(values.cpuList) == "table" then
            local busy = 0
            for _, cpu in ipairs(values.cpuList) do
                if type(cpu) == "table" and (cpu.isBusy or cpu.busy) then busy = busy + 1 end
            end
            values.cpus, values.cpusBusy = #values.cpuList, busy
        end
        values.cpuList = nil
        local online = values.online
        if online == nil then online = values.connected end
        if online == nil then online = type(values.energy) == "number" end
        online = online == true
        if bridge and online ~= state.online then
            addEvent(online and "ME network online" or "ME network offline", online and colors.lime or colors.red)
        end
        state.online = online
        state.storage = values
    end,
    lines = function()
        local s = state.storage
        local list = {
            { ("Energy %s/%s AE  in %s  use %s AE/t"):format(short(s.energy), short(s.energyMax), short(s.energyIn), short(s.energyUse)), colors.white },
            { ("Items %s  Fluids %s  Chemicals %s"):format(pct(ratio(s.itemsUsed, s.itemsTotal)), pct(ratio(s.fluidsUsed, s.fluidsTotal)), pct(ratio(s.chemUsed, s.chemTotal))), colors.white },
        }
        if type(s.extItemsTotal) == "number" and s.extItemsTotal > 0 then
            list[#list + 1] = { ("External item storage %s"):format(pct(ratio(s.extItemsUsed, s.extItemsTotal))), colors.lightGray }
        end
        if s.cpus then list[#list + 1] = { ("Crafting CPUs %d busy of %d"):format(s.cpusBusy, s.cpus), s.cpus == 0 and colors.orange or colors.lightGray } end
        return list
    end,
}

local function readTracked()
    local names = {}
    for name in pairs(items) do names[#names + 1] = name end
    local amounts, failed = {}, false
    local tasks = {}
    for i, name in ipairs(names) do
        tasks[i] = function()
            local value, err = api({ "getItem" }, { name = name })
            if type(value) == "table" then
                amounts[name] = amountOf(value)
                local entry = items[name]
                if entry and not entry.display and value.displayName then entry.display = displayOf(value) end
            elseif err == nil then
                amounts[name] = 0
            else
                failed = true
            end
        end
    end
    if #tasks > 0 then parallel.waitForAll(table.unpack(tasks)) end
    if failed then
        local list = listCall({ "getItems", "listItems" })
        if list then
            local stored = {}
            for _, item in ipairs(list) do
                if type(item) == "table" and item.name then stored[item.name] = (stored[item.name] or 0) + amountOf(item) end
            end
            for _, name in ipairs(names) do
                if amounts[name] == nil then amounts[name] = stored[name] or 0 end
            end
        end
    end
    return amounts
end

local function rateOf(name)
    local points = state.history[name]
    if not points or #points < 2 then return nil end
    local first, last = points[1], points[#points]
    local span = last.t - first.t
    if span < RATE_MIN_SPAN then return nil end
    return (last.amount - first.amount) / span * 3600
end

CAPS[#CAPS + 1] = {
    key = "items",
    interval = ITEM_SECONDS,
    run = function()
        if not state.online then return end
        local amounts = readTracked()
        local now = os.clock()
        for name, amount in pairs(amounts) do
            local points = state.history[name] or {}
            state.history[name] = points
            if #points < 2 or now - points[#points - 1].t >= RATE_POINT then
                points[#points + 1] = { t = now, amount = amount }
            else
                points[#points] = { t = now, amount = amount }
            end
            while #points > 2 and now - points[1].t > RATE_WINDOW do table.remove(points, 1) end
        end
        state.amounts = amounts
    end,
}

local pending = {}

CAPS[#CAPS + 1] = {
    key = "stock",
    interval = STOCK_SECONDS,
    run = function()
        if not state.online then return end
        local names = {}
        for name in pairs(items) do names[#names + 1] = name end
        for _, name in ipairs(names) do
            local entry = items[name]
            local amount = state.amounts[name]
            if entry and entry.min and entry.min > 0 and type(amount) == "number" then
                if amount >= entry.min then
                    state.crafting[name] = nil
                    if state.notes[name] then
                        addEvent(displayName(name) .. ": stocked, " .. short(amount), colors.lime)
                        state.notes[name] = nil
                    end
                else
                    local crafting = isCrafting(name)
                    if crafting == nil then crafting = pending[name] ~= nil and os.clock() - pending[name] < CRAFT_GRACE end
                    state.crafting[name] = crafting
                    if not crafting then
                        local count = entry.min - amount
                        if entry.batch and entry.batch > 0 then count = math.min(count, entry.batch) end
                        local ok, err = craft(name, count)
                        if ok then
                            pending[name] = os.clock()
                            state.crafting[name] = true
                            noteFor(name, ("crafting %s, have %s of %s"):format(short(count), short(amount), short(entry.min)), colors.lightBlue)
                        else
                            noteFor(name, "craft failed: " .. tostring(err), colors.orange)
                        end
                    end
                end
            end
        end
    end,
}

state.chest = { imported = 0, exported = 0, byName = {}, probed = -1000 }

local DIRECTIONS = { "up", "down", "north", "south", "east", "west" }
local IS_DIRECTION = {}
for _, dir in ipairs(DIRECTIONS) do IS_DIRECTION[dir] = true end
local PROBE_SECONDS = 60
local FULL_SECONDS = 60
local CHEST_SLOTS = 27
local EVERYTHING = 100000

local function chestSetting()
    local value = settings.get(PREFIX .. "chest")
    return type(value) == "string" and value or ""
end

local function fuelItem()
    local value = settings.get(PREFIX .. "fuelItem")
    return (type(value) == "string" and value ~= "") and value or "minecraft:coal"
end

local function fuelKeep()
    return tonumber(settings.get(PREFIX .. "fuelKeep")) or 128
end

local moveStyle = "target first"

local function moveItems(name, target, filter)
    local fn = method({ name })
    if not fn then return nil, "no method " .. name end
    for attempt = 1, 2 do
        local result
        if moveStyle == "target first" then
            result = table.pack(pcall(fn, IS_DIRECTION[target] and ("@" .. target) or target, filter))
        else
            local old = {}
            for key, value in pairs(filter) do old[key] = value end
            if old.fromSlot then old.fromSlot = old.fromSlot - 1 end
            result = table.pack(pcall(fn, old, target))
        end
        if not result[1] and attempt == 1 and tostring(result[2]):find("bad argument #1", 1, true) then
            moveStyle = moveStyle == "target first" and "filter first" or "target first"
        else
            if not result[1] then return nil, tostring(result[2]) end
            if result[2] == nil and result[3] ~= nil then return nil, tostring(result[3]) end
            return result[2], result[3]
        end
    end
end

local function probeSides()
    local chest = state.chest
    chest.probed = os.clock()
    local found, tasks, answers = {}, {}, {}
    for i, dir in ipairs(DIRECTIONS) do
        tasks[i] = function()
            local value, why = moveItems("importItem", dir, { name = fuelItem(), count = 0 })
            answers[dir] = tostring(value) .. " " .. tostring(why)
            if value ~= nil and why == nil then found[#found + 1] = dir end
        end
    end
    parallel.waitForAll(table.unpack(tasks))
    table.sort(found)
    chest.sides, chest.answers = found, answers
end

local function locateChest()
    local chest = state.chest
    local wanted = chestSetting()
    if wanted == "off" then return nil, nil, "off" end
    if IS_DIRECTION[wanted] then return wanted, "side" end
    if wanted ~= "" then
        if peripheral.isPresent(wanted) then return wanted, "name" end
        return nil, nil, wanted .. " not found on the cable"
    end
    local found = {}
    for _, name in ipairs(peripheral.getNames()) do
        if name:find("ender_chest", 1, true) and peripheral.hasType(name, "inventory") then found[#found + 1] = name end
    end
    table.sort(found)
    if #found == 1 then return found[1], "name" end
    if #found > 1 then return nil, nil, ("%d ender chests on the cable, pick one: %s"):format(#found, table.concat(found, " ")) end
    if not chest.sides or os.clock() - chest.probed >= PROBE_SECONDS then probeSides() end
    if #chest.sides == 1 then return chest.sides[1], "side" end
    if #chest.sides > 1 then return nil, nil, "inventories " .. table.concat(chest.sides, ", ") .. " of the bridge, pick one" end
    return nil, nil, "no ender chest next to the bridge or on the cable"
end

local function reason(err, mode)
    if err == "INVENTORY_NOT_FOUND" then
        if mode == "side" then return "no chest there next to the bridge" end
        return "the bridge can not reach the chest, the computer and the bridge must be on the same cable"
    end
    return tostring(err or "ME did not take everything")
end

local function moved(value)
    return math.max(0, math.floor(tonumber(value) or 0))
end

local function exportFuel(target, fuel, count)
    local total, why = 0, nil
    for _ = 1, 8 do
        if total >= count then break end
        local value
        value, why = moveItems("exportItem", target, { name = fuel, count = count - total })
        if moved(value) == 0 then break end
        total = total + moved(value)
    end
    return total, why
end

local function importNamed(chest, target, fuel, keep)
    local ok, list = pcall(peripheral.call, target, "list")
    if not ok or type(list) ~= "table" then return 0, "can not read " .. target end
    local okSize, size = pcall(peripheral.call, target, "size")
    chest.size = okSize and size or nil
    local fuelSlots, fuelHave, jobs, used = {}, 0, {}, 0
    for slot, item in pairs(list) do
        used = used + 1
        if keep > 0 and item.name == fuel then
            fuelSlots[#fuelSlots + 1] = { slot = slot, count = item.count }
            fuelHave = fuelHave + item.count
        else
            jobs[#jobs + 1] = { slot = slot, name = item.name, count = item.count }
        end
    end
    local excess = keep > 0 and fuelHave - keep or 0
    table.sort(fuelSlots, function(a, b) return a.slot > b.slot end)
    for _, entry in ipairs(fuelSlots) do
        if excess <= 0 then break end
        local count = math.min(excess, entry.count)
        jobs[#jobs + 1] = { slot = entry.slot, name = fuel, count = count, fuel = true }
        excess = excess - count
    end
    local tasks = {}
    for i, job in ipairs(jobs) do
        tasks[i] = function()
            local value, why = moveItems("importItem", target, { name = job.name, fromSlot = job.slot, count = job.count })
            job.moved, job.err = moved(value), why
        end
    end
    if #tasks > 0 then parallel.waitForAll(table.unpack(tasks)) end
    local total, failed = 0, nil
    for _, job in ipairs(jobs) do
        total = total + job.moved
        if job.moved > 0 then chest.byName[job.name] = (chest.byName[job.name] or 0) + job.moved end
        if job.fuel then fuelHave = fuelHave - job.moved end
        if job.moved >= job.count and not job.fuel then used = used - 1 end
        if job.moved < job.count and not failed then failed = reason(job.err, "name") end
    end
    chest.fuelNote = nil
    if keep > 0 and fuelHave < keep then
        local sent, why = exportFuel(target, fuel, keep - fuelHave)
        if sent > 0 and fuelHave == 0 then used = used + 1 end
        fuelHave = fuelHave + sent
        chest.exported = chest.exported + sent
        if sent == 0 then
            if why == "INVENTORY_NOT_FOUND" then failed = failed or reason(why, "name") else chest.fuelNote = "no " .. fuel .. " in ME" end
        end
    end
    chest.fuel, chest.used = fuelHave, used
    return total, failed
end

local function importSide(chest, target, fuel, keep)
    chest.size, chest.used = nil, nil
    local reserved = keep > 0 and math.ceil(keep / 64) or 0
    local total, failed = 0, nil
    if keep <= 0 or not chest.fullAt or os.clock() - chest.fullAt >= FULL_SECONDS then
        chest.fullAt = os.clock()
        local fuelIn, why = 0, nil
        if keep > 0 then
            local value
            value, why = moveItems("importItem", target, { name = fuel, count = EVERYTHING })
            fuelIn = moved(value)
            if why == "INVENTORY_NOT_FOUND" then return 0, reason(why, "side") end
        end
        local value
        value, why = moveItems("importItem", target, { count = EVERYTHING })
        if why == "INVENTORY_NOT_FOUND" then return 0, reason(why, "side") end
        total = moved(value)
        local before = chest.fuel or 0
        if fuelIn > before then total = total + fuelIn - before end
        chest.fuelNote = nil
        if keep > 0 then
            local sent = exportFuel(target, fuel, keep)
            if sent == 0 then chest.fuelNote = "no " .. fuel .. " in ME" end
            chest.exported = chest.exported + math.max(0, sent - math.min(fuelIn, before))
            chest.fuel = sent
        else
            chest.fuel = 0
        end
    else
        local tasks, results = {}, {}
        for slot = reserved + 1, CHEST_SLOTS do
            tasks[#tasks + 1] = function()
                local value, why = moveItems("importItem", target, { fromSlot = slot, count = 64 })
                results[#results + 1] = { moved = moved(value), err = why }
            end
        end
        parallel.waitForAll(table.unpack(tasks))
        for _, result in ipairs(results) do
            total = total + result.moved
            if result.err and not failed then failed = reason(result.err, "side") end
        end
    end
    return total, failed
end

CAPS[#CAPS + 1] = {
    key = "chest",
    interval = CHEST_SECONDS,
    run = function()
        local chest = state.chest
        if not state.online then return end
        local target, mode, note = locateChest()
        if target ~= chest.name then
            if target then addEvent("turtle chest " .. (mode == "side" and (target .. " of the bridge") or target), colors.lime) end
            chest.name, chest.fullAt, chest.fuel = target, nil, nil
        end
        chest.mode, chest.note, chest.err = mode, note, nil
        if not target then return end
        local fuel, keep = fuelItem(), fuelKeep()
        local total, failed
        if mode == "side" then
            total, failed = importSide(chest, target, fuel, keep)
            if failed == reason("INVENTORY_NOT_FOUND", "side") then chest.probed = -1000 end
        else
            total, failed = importNamed(chest, target, fuel, keep)
        end
        chest.imported = chest.imported + total
        chest.keep, chest.fuelItem, chest.err = keep, fuel, failed
        if total > 0 then
            chest.last = os.clock()
            addEvent(("imported %s items from the turtle chest"):format(short(total)), colors.lightBlue)
        end
        if failed and failed ~= chest.lastFail then addEvent("turtle chest: " .. failed, colors.orange) end
        chest.lastFail = failed
    end,
    lines = function()
        local chest = state.chest
        if not chest.name then
            if chest.note and chest.note ~= "off" then return { { "Turtle chest: " .. chest.note, colors.gray } } end
            return {}
        end
        local where = chest.mode == "side" and (chest.name .. " of the bridge") or (tostring(chest.used or "?") .. "/" .. tostring(chest.size or "?") .. " slots")
        return {
            { ("Turtle chest %s, %s %s/%s, imported %s"):format(where, (chest.fuelItem or "?"):gsub("^.*:", ""), short(chest.fuel), short(chest.keep), short(chest.imported)),
                chest.err and colors.orange or colors.white },
            chest.err and { chest.err, colors.orange } or nil,
        }
    end,
}

state.top = {}

CAPS[#CAPS + 1] = {
    key = "top",
    interval = TOP_SECONDS,
    run = function()
        if not state.online then return end
        local list = listCall({ "getItems", "listItems" })
        if not list then return end
        local total, entries = 0, {}
        for _, item in ipairs(list) do
            if type(item) == "table" and item.name then
                local amount = amountOf(item)
                total = total + amount
                entries[#entries + 1] = { name = item.name, display = displayOf(item), amount = amount }
            end
        end
        table.sort(entries, function(a, b) return a.amount > b.amount end)
        local top = {}
        for i = 1, math.min(TOP_COUNT, #entries) do top[i] = entries[i] end
        state.top, state.types, state.totalItems = top, #entries, total
    end,
}

local turtleMined = {}

local function trackTurtle(id, message)
    if type(message) ~= "table" or message.type ~= "status" or type(message.stats) ~= "table" or type(message.stats.mined) ~= "table" then return end
    local chest = state.chest
    local last = turtleMined[id]
    local copy = {}
    for name, count in pairs(message.stats.mined) do
        if type(name) == "string" and type(count) == "number" then
            copy[name] = count
            local before = last and last[name] or 0
            local delta = count >= before and count - before or count
            if last and delta > 0 and chest.mode == "side" then chest.byName[name] = (chest.byName[name] or 0) + delta end
        end
    end
    turtleMined[id] = copy
end

local function chestStatus()
    local chest = state.chest
    local list = {}
    for name, count in pairs(chest.byName) do list[#list + 1] = { name = name, display = displayName(name):gsub("^.*:", ""), amount = count } end
    table.sort(list, function(a, b) return a.amount > b.amount end)
    while #list > 10 do table.remove(list) end
    return {
        name = chest.name, mode = chest.mode, note = chest.note, err = chest.err, size = chest.size, used = chest.used,
        fuel = chest.fuel, keep = chest.keep, fuelItem = chest.fuelItem, fuelNote = chest.fuelNote,
        imported = chest.imported, exported = chest.exported, ago = chest.last and math.floor(os.clock() - chest.last) or nil,
        top = list,
    }
end

local function trackedList()
    local list = {}
    for name, entry in pairs(items) do
        local note = state.notes[name]
        list[#list + 1] = {
            name = name,
            display = entry.display or name,
            amount = state.amounts[name],
            rate = rateOf(name),
            watch = entry.watch == true,
            min = entry.min,
            batch = entry.batch,
            crafting = state.crafting[name] == true,
            note = note and note.text or nil,
        }
    end
    table.sort(list, function(a, b) return a.display:lower() < b.display:lower() end)
    return list
end

local function stateOf()
    if not bridge then return "NO ME BRIDGE", colors.red end
    if not state.online then return "ME OFFLINE", colors.red end
    local low = 0
    for name, entry in pairs(items) do
        local amount = state.amounts[name]
        if entry.min and entry.min > 0 and type(amount) == "number" and amount < entry.min then low = low + 1 end
    end
    if low > 0 then return ("%d BELOW STOCK"):format(low), colors.orange end
    if state.chest.name and state.chest.err then return "TURTLE CHEST PROBLEM", colors.orange end
    return "ONLINE", colors.lime
end

local function statusMessage()
    local text, color = stateOf()
    local sent = {}
    for i = 1, math.min(SENT_EVENTS, #events) do sent[i] = events[i] end
    return {
        type = "status",
        kind = "me",
        id = os.getComputerID(),
        label = os.getComputerLabel(),
        version = version,
        found = bridge ~= nil,
        online = state.online,
        state = text,
        stateColor = color,
        storage = state.storage,
        items = trackedList(),
        chest = chestStatus(),
        top = state.top,
        types = state.types,
        totalItems = state.totalItems,
        events = sent,
        time = os.epoch("utc"),
    }
end

local function setWatch(query, on, display)
    local name, found = resolve(query)
    if not name then return false, found end
    local entry = items[name] or {}
    entry.display = display or found or entry.display
    entry.watch = on
    items[name] = entry
    trimItem(name)
    saveItems()
    local text = (on and "watching " or "stopped watching ") .. (entry.display or name)
    addEvent(text, colors.lightBlue)
    return true, text
end

local function setStock(query, min, batch, display)
    local name, found = resolve(query)
    if not name then return false, found end
    min = tonumber(min)
    if not min or min < 0 then return false, "minimum amount expected" end
    batch = tonumber(batch)
    local entry = items[name] or {}
    entry.display = display or found or entry.display
    entry.min = min > 0 and math.floor(min) or nil
    entry.batch = (min > 0 and batch and batch > 0) and math.floor(batch) or nil
    items[name] = entry
    state.notes[name] = nil
    pending[name] = nil
    trimItem(name)
    saveItems()
    local label = entry.display or name
    local text = min > 0 and ("keeping %s of %s%s"):format(short(entry.min), label, entry.batch and (", batches of " .. entry.batch) or "") or ("stopped stocking " .. label)
    addEvent(text, colors.lightBlue)
    return true, text
end

local function craftNow(query, count, who)
    local name, found = resolve(query)
    if not name then return false, found end
    count = tonumber(count)
    if not count or count < 1 then return false, "amount expected" end
    count = math.floor(count)
    local ok, err = craft(name, count)
    local label = found or displayName(name)
    if not ok then
        addEvent(("craft %s %s failed: %s"):format(short(count), label, tostring(err)), colors.orange)
        return false, "craft failed: " .. tostring(err)
    end
    addEvent(("crafting %s %s for %s"):format(short(count), label, who), colors.lightBlue)
    return true, ("crafting %s %s"):format(short(count), label)
end

local function setChest(value)
    value = tostring(value or "")
    value = value:lower()
    if value ~= "" and value ~= "off" and not IS_DIRECTION[value] and not peripheral.isPresent(value) then
        return false, value .. " is no direction (up, down, north, south, east, west) and not on the cable"
    end
    settings.set(PREFIX .. "chest", value)
    settings.save()
    state.chest.lastFail = nil
    state.chest.probed = -1000
    local text = value == "" and "turtle chest: find automatically" or (value == "off" and "turtle chest off"
        or ("turtle chest " .. value .. (IS_DIRECTION[value] and " of the bridge" or "")))
    addEvent(text, colors.lightBlue)
    return true, text
end

local function setFuel(item, keep)
    keep = tonumber(keep)
    if not keep or keep < 0 then return false, "amount expected" end
    item = tostring(item or "")
    if item == "" then item = fuelItem() end
    if not item:find(":", 1, true) then
        local name, found = resolve(item)
        if not name then return false, found end
        item = name
    end
    settings.set(PREFIX .. "fuelItem", item)
    settings.set(PREFIX .. "fuelKeep", math.floor(keep))
    settings.save()
    local text = keep > 0 and ("keeping %d %s in the turtle chest"):format(keep, item) or "no fuel in the turtle chest"
    addEvent(text, colors.lightBlue)
    return true, text
end

local function readFile(path)
    if not fs.exists(path) then return nil end
    local file = fs.open(path, "r")
    if not file then return nil end
    local content = file.readAll() or ""
    file.close()
    return content
end

local function serialize(value)
    local ok, text = pcall(textutils.serialize, value, { compact = true })
    if ok then return text end
    return tostring(value)
end

local function writeApi(out)
    if bridgeName then
        out.writeLine("peripheral " .. bridgeName .. " types " .. serialize({ peripheral.getType(bridgeName) }))
        local methods = peripheral.getMethods(bridgeName) or {}
        table.sort(methods)
        out.writeLine("methods: " .. table.concat(methods, " "))
        local list, err = listCall({ "getItems", "listItems" })
        if list then
            out.writeLine(("item types: %d"):format(#list))
            out.writeLine("first item: " .. serialize(list[1]))
        else
            out.writeLine("item list failed: " .. tostring(err))
        end
        local craftables, craftErr = listCall({ "getCraftableItems", "listCraftableItems" })
        out.writeLine(craftables and ("craftable types: %d"):format(#craftables) or ("craftable list failed: " .. tostring(craftErr)))
        local cpus, cpuErr = api({ "getCraftingCPUs" })
        out.writeLine("cpus: " .. (cpus and serialize(cpus) or tostring(cpuErr)))
    else
        out.writeLine("no ME bridge connected")
    end
end

local function diagText()
    local ok, config = pcall(dofile, "/config.lua")
    if not ok or type(config) ~= "table" or type(config.diagText) ~= "function" then return nil end
    return config.diagText("mebridge", {
        { "state", function()
            return {
                ("state %s, bridge %s, online %s, last error %s"):format(select(1, stateOf()), tostring(bridgeName), tostring(state.online), tostring(lastError)),
                "storage " .. serialize(state.storage),
            }
        end },
        { "watched and stocked items", function() return serialize(trackedList()) end },
        { "turtle chest", function()
            local lines = { ("setting %q, fuel %s keep %d, status %s"):format(chestSetting(), fuelItem(), fuelKeep(), serialize(chestStatus())) }
            probeSides()
            for _, dir in ipairs(DIRECTIONS) do lines[#lines + 1] = ("importItem count 0 %s -> %s"):format(dir, tostring(state.chest.answers[dir])) end
            lines[#lines + 1] = "move style " .. moveStyle
            return table.concat(lines, "\n")
        end },
        { "most stored", function() return ("%s types, %s items, top %s"):format(tostring(state.types), tostring(state.totalItems), serialize(state.top)) end },
        { "bridge api", function()
            local lines = {}
            writeApi({ writeLine = function(text) lines[#lines + 1] = text end })
            return lines
        end },
        { LOG_FILE .. " (end)", config.fileTail(LOG_FILE, 6000) },
    })
end

local function uploadLogs()
    if not http then return false, "http is disabled" end
    local out = fs.open("/upload.log", "w")
    if not out then return false, "cannot write /upload.log" end
    out.writeLine("===== mebridge " .. tostring(os.getComputerLabel() or os.getComputerID()) .. " v" .. version .. " =====")
    out.writeLine("state " .. select(1, stateOf()))
    out.writeLine("storage: " .. serialize(state.storage))
    out.writeLine("items: " .. serialize(trackedList()))
    out.writeLine("===== bridge api =====")
    writeApi(out)
    for _, path in ipairs({ LOG_FILE .. ".old", LOG_FILE }) do
        local content = readFile(path)
        if content then
            out.writeLine("===== " .. path .. " =====")
            out.write(content)
        end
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

local KNOWN = {
    status = true, find = true, watch = true, unwatch = true, stock = true, craft = true,
    name = true, update = true, reboot = true, log = true, diag = true, chest = true, fuel = true,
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
    elseif command == "find" then
        local results, err = search(message.value)
        if not results then return respond(id, command, false, "search failed: " .. tostring(err)) end
        local total = #results
        while #results > MAX_RESULTS do table.remove(results) end
        respond(id, command, true, ("%d found"):format(total), { results = results, total = total })
    elseif command == "watch" or command == "unwatch" then
        respond(id, command, setWatch(message.name, command == "watch", message.display))
    elseif command == "stock" then
        respond(id, command, setStock(message.name, message.min, message.batch, message.display))
    elseif command == "craft" then
        respond(id, command, craftNow(message.name, message.count, who))
    elseif command == "log" then
        local ok, code = uploadLogs()
        respond(id, command, ok, ok and ("log uploaded, pastebin code " .. code) or code)
    elseif command == "chest" then
        respond(id, command, setChest(message.value))
    elseif command == "fuel" then
        respond(id, command, setFuel(message.item, message.keep))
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

local function controlLoop()
    local lastRun = {}
    local lastStatus = -100
    while true do
        if not bridge or not peripheral.isPresent(bridgeName) or SIDES[bridgeName] then
            if os.clock() - lastScan >= RESCAN_SECONDS then findBridge() end
            if not bridge and state.online then
                state.online = false
                state.storage = {}
            end
        end
        for _, cap in ipairs(CAPS) do
            if bridge and os.clock() - (lastRun[cap.key] or -1000) >= cap.interval then
                lastRun[cap.key] = os.clock()
                local ok, err = pcall(cap.run, cap)
                if not ok and err == TERMINATED then error(err, 0) end
                if not ok and err ~= lastError then
                    lastError = err
                    addEvent(cap.key .. " error: " .. tostring(err), colors.red)
                end
            end
        end
        if modemSide and os.clock() - lastStatus >= STATUS_SECONDS then
            lastStatus = os.clock()
            pcall(rednet.broadcast, statusMessage(), protocol())
        end
        sleep(1)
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
        elseif proto == protocol("stripminer") then
            pcall(trackTurtle, id, message)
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

local function itemLine(item)
    local text = ("%s %s"):format(item.display, short(item.amount))
    if item.min then text = text .. "/" .. short(item.min) end
    if item.rate then text = text .. (" %s%s/h"):format(item.rate >= 0 and "+" or "", short(math.floor(item.rate + 0.5))) end
    if item.crafting then text = text .. " crafting" end
    local color = colors.white
    if item.min and type(item.amount) == "number" and item.amount < item.min then color = colors.orange end
    return text, color
end

local function draw()
    local w, h = term.getSize()
    term.setBackgroundColor(colors.black)
    term.clear()
    local group = settings.get("strip.group")
    local title = " " .. (os.getComputerLabel() or "ME Bridge")
    local right = ((group and group ~= "") and ("[" .. group .. "] ") or "") .. "v" .. version .. " "
    line(1, title .. string.rep(" ", math.max(1, w - #title - #right)) .. right, colors.white, colors.blue)
    local text, color = stateOf()
    line(2, text, color)
    local y = 3
    if not modemSide then
        line(y, "No wireless modem: the remote can not reach this computer.", colors.orange)
        y = y + 1
    end
    if bridge then
        for _, cap in ipairs(CAPS) do
            if cap.lines then
                for _, entry in ipairs(cap.lines()) do
                    line(y, entry[1], entry[2])
                    y = y + 1
                end
            end
        end
    end
    local list = trackedList()
    if #list > 0 then
        y = y + 1
        local rows = math.max(1, math.floor((h - y - 1) / 2))
        for i = 1, math.min(#list, rows) do
            local itemText, itemColor = itemLine(list[i])
            line(y, itemText, itemColor)
            y = y + 1
        end
    end
    y = y + 1
    for i = 1, h - y do
        local event = events[i]
        if event then line(y + i - 1, event.t .. " " .. event.text, event.color) end
    end
    line(h, "F find W watch S stock C craft T chest P N G U", colors.lightGray)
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

local function pause(text)
    print(text)
    term.setTextColor(colors.lightGray)
    print("Press any key")
    os.pullEvent("char")
end

local function pickItem(prompt)
    local query = ask(prompt, "part of the name or the full id like minecraft:iron_ingot")
    if not query or query == "" then return nil end
    if query:find(":", 1, true) then return query end
    print("Searching...")
    local results, err = search(query)
    if not results then return pause("Search failed: " .. tostring(err)) end
    if #results == 0 then return pause("Nothing found.") end
    if #results == 1 then return results[1].name, results[1].display end
    local _, h = term.getSize()
    local shown = math.min(#results, h - 3)
    term.clear()
    term.setCursorPos(1, 1)
    for i = 1, shown do
        local item = results[i]
        print(("%2d %s %s%s"):format(i, item.display, short(item.amount), item.craftable and " (craftable)" or ""))
    end
    write("Number (Enter = back): ")
    local item = results[tonumber(read()) or 0]
    if item then return item.name, item.display end
    return nil
end

local function uiLoop()
    if modemSide and settings.get("strip.group") == nil then
        local group = ask("Group (like a password, empty = public)", "Use the same group on your remote.")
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
            if key == "f" then
                local name, display = pickItem("Find item")
                if name then
                    local results = search(name) or {}
                    local amount = results[1] and results[1].name == name and results[1].amount or 0
                    pause(("%s (%s): %s stored"):format(display or name, name, short(amount)))
                end
            elseif key == "w" then
                local name, display = pickItem("Watch or unwatch item")
                if name then
                    local entry = items[name]
                    local _, text = setWatch(name, not (entry and entry.watch), display)
                    pause(text)
                end
            elseif key == "s" then
                local name, display = pickItem("Keep item in stock")
                if name then
                    local entry = items[name] or {}
                    local value = ask("Minimum amount of " .. (display or name), ("now %s, 0 = stop, optional batch size after a space"):format(entry.min and short(entry.min) or "off"))
                    local min, batch = tostring(value or ""):match("^%s*(%d+)%s*(%d*)")
                    if min then
                        local _, text = setStock(name, tonumber(min), tonumber(batch), display)
                        pause(text)
                    end
                end
            elseif key == "c" then
                local name, display = pickItem("Craft item")
                if name then
                    local count = tonumber(ask("Amount of " .. (display or name)))
                    if count then
                        local _, text = craftNow(name, count, "terminal")
                        pause(text)
                    end
                end
            elseif key == "t" then
                local value = ask("Turtle chest", "current: " .. (chestSetting() == "" and "automatic" or chestSetting()) .. ", side of the bridge (up, down, north, ...), peripheral name, empty = automatic, off = off")
                if value then
                    local _, text = setChest(value)
                    local keep = ask("Fuel to keep in the chest", ("now %d %s, 0 = none, Enter = keep"):format(fuelKeep(), fuelItem()))
                    if keep and keep ~= "" then
                        local _, fuelText = setFuel(nil, keep)
                        text = text .. ", " .. fuelText
                    end
                    pause(text)
                end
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
                pause(ok and ("Pastebin code: " .. code) or code)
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

findBridge()
addEvent("program started", colors.white)

local ok, err = pcall(parallel.waitForAny, guarded("control", controlLoop), guarded("network", netLoop), guarded("screen", uiLoop))
term.setBackgroundColor(colors.black)
term.setTextColor(colors.white)
term.clear()
term.setCursorPos(1, 1)
if not ok and err == TERMINATED then
    pcall(addEvent, "program terminated", colors.orange)
    print("Program stopped. Run mebridge to start it again.")
    return
end
pcall(addEvent, "program crashed: " .. tostring(err), colors.red)
print("Program crashed:")
print(tostring(err))
print("Rebooting in 5 seconds...")
sleep(5)
os.reboot()
