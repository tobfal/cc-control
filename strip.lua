local config = dofile("/config.lua")
local comms = dofile("/comms.lua")
local slots = dofile("/slots.lua")
local nav = dofile("/nav.lua")
local tools = dofile("/tools.lua")
local log = dofile("/log.lua")
local pos = dofile("/pos.lua")
local args = { ... }
local mode = args[1]

comms.restoreTool()
slots.arrange()

local CHEST_SLOT = config.get("chestSlot")
local MIN_FUEL = config.get("minFuel")
local REFUEL_TARGET = math.max(MIN_FUEL, config.get("refuelTarget"))
local MODEM_SLOT = config.get("modemSlot")
local COMM_INTERVAL = config.get("commInterval")
local DROP_TRASH = config.get("dropTrash")
local VEIN = config.get("veinMine")
local VEIN_LIMIT = config.get("veinLimit")
local VEIN_RESERVE = VEIN and 4 * VEIN_LIMIT or 0
local Y_RANGE = math.max(1, config.get("yRange"))

local function withinRange(dir)
    local y = nav.y() + (dir == "up" and 1 or dir == "down" and -1 or 0)
    return math.abs(y) <= Y_RANGE
end
local SCANNER_SLOT = config.get("scannerSlot")
local SCAN_RADIUS = config.get("scanRadius")
local LINE_GAP = 2 * (tonumber(SCAN_RADIUS) or 8) + 1
local SCAN_INTERVAL = config.get("scanInterval")
local SCAN_BUDGET = config.get("scanBudget")
local TARGETS = config.targetSet(config.get("targets"))
local hasScanner = config.get("geoScan") and slots.isScanner(turtle.getItemDetail(SCANNER_SLOT))
local FUEL_FROM_CHEST = config.get("fuelFromChest")
local PERIPHERAL_SIDES = { up = "top", down = "bottom", front = "front" }
local SUCK = { up = turtle.suckUp, down = turtle.suckDown, front = turtle.suck }

local branches, branchLength, spacing

local hasComms = comms.init()

local SLOTS = {}
for slot = 1, 16 do
    if slot ~= CHEST_SLOT and not (hasComms and slot == MODEM_SLOT) and not (hasScanner and slot == SCANNER_SLOT) then
        SLOTS[#SLOTS + 1] = slot
    end
end

local SIDES = {
    front = {
        detect = turtle.detect, dig = turtle.dig, place = turtle.place,
        drop = turtle.drop, attack = turtle.attack, inspect = turtle.inspect,
    },
    up = {
        detect = turtle.detectUp, dig = turtle.digUp, place = turtle.placeUp,
        drop = turtle.dropUp, attack = turtle.attackUp, inspect = turtle.inspectUp,
    },
    down = {
        detect = turtle.detectDown, dig = turtle.digDown, place = turtle.placeDown,
        drop = turtle.dropDown, attack = turtle.attackDown, inspect = turtle.inspectDown,
    },
}

local unloading = false
local unload
local abort = false
local stepsSinceCheckIn = 0
local checkIn
local statusPhase
local logProgress
local stats = { moves = 0, scans = 0, ores = 0, unloads = 0, fuelTaken = 0, started = os.clock(), mined = {} }
local stopRequested = false
local updateRequested = false
local veinBudget = 0

local function unlimited()
    return turtle.getFuelLevel() == "unlimited"
end

local function refuel(target)
    if unlimited() then return end
    target = math.min(target, turtle.getFuelLimit())
    for _, slot in ipairs(SLOTS) do
        if turtle.getFuelLevel() >= target then break end
        if turtle.getItemCount(slot) > 0 then
            turtle.select(slot)
            while turtle.getFuelLevel() < target do
                local before = turtle.getFuelLevel()
                if not turtle.refuel(1) or turtle.getFuelLevel() <= before then break end
            end
        end
    end
    turtle.select(SLOTS[1])
end

local lastFetchFail = -math.huge

local function tryFetchFuel(target)
    if not FUEL_FROM_CHEST or unloading or unlimited() then return false end
    if os.clock() - lastFetchFail < 60 then return false end
    local before = turtle.getFuelLevel()
    unload(false, target)
    if turtle.getFuelLevel() <= before then
        lastFetchFail = os.clock()
        log.write("fuel fetch from chest: nothing taken (fuel %s)", tostring(before))
        return false
    end
    log.write("fuel fetch from chest: %s -> %s", tostring(before), tostring(turtle.getFuelLevel()))
    return true
end

local function ensureFuel()
    if unlimited() or turtle.getFuelLevel() >= math.max(MIN_FUEL, 1) then return end
    refuel(REFUEL_TARGET)
    if turtle.getFuelLevel() < math.max(MIN_FUEL, 1) then tryFetchFuel(REFUEL_TARGET) end
    while turtle.getFuelLevel() == 0 do
        print("Out of fuel. Put fuel into the inventory.")
        os.pullEvent("turtle_inventory")
        refuel(REFUEL_TARGET)
    end
end

local function freeSlots()
    local n = 0
    for _, slot in ipairs(SLOTS) do
        if turtle.getItemCount(slot) == 0 then n = n + 1 end
    end
    return n
end

local function hasChest()
    return slots.isChest(turtle.getItemDetail(CHEST_SLOT))
end

local function isOre(ok, data)
    if not ok or type(data) ~= "table" or type(data.name) ~= "string" then return false end
    local tags = data.tags or {}
    if tags["c:ores"] or tags["forge:ores"] or config.extraOres[data.name] then return true end
    return data.name:find("_ore$") ~= nil
end

local function dropTrash()
    if not DROP_TRASH then return end
    for _, slot in ipairs(SLOTS) do
        local item = turtle.getItemDetail(slot)
        if item and config.trash[item.name] then
            turtle.select(slot)
            turtle.dropDown()
        end
    end
    turtle.select(SLOTS[1])
end

local function waitForInventory(seconds)
    local timer = os.startTimer(seconds)
    while true do
        local event, id = os.pullEvent()
        if event == "turtle_inventory" or (event == "timer" and id == timer) then return end
    end
end

local function ensureSpace(minFree)
    if unloading or freeSlots() >= minFree then return end
    dropTrash()
    if freeSlots() >= minFree then return end
    if unload() then return end
    while freeSlots() == 0 do
        print("Inventory full and cannot unload, waiting...")
        waitForInventory(15)
        if unload() then return end
    end
end

local function clear(side)
    while side.detect() do
        ensureSpace(1)
        local ok, reason = side.dig()
        if not ok then return false, reason end
        sleep(0.3)
    end
    return true
end

local function fuelSlotToKeep()
    local fallback
    for _, slot in ipairs(SLOTS) do
        local item = turtle.getItemDetail(slot)
        if item then
            if config.preferredFuel[item.name] then return slot end
            if not fallback then
                turtle.select(slot)
                if turtle.refuel(0) then fallback = slot end
            end
        end
    end
    return fallback
end

local function dump(side)
    refuel(REFUEL_TARGET)
    local keep = fuelSlotToKeep()
    local tally = {}
    for _, slot in ipairs(SLOTS) do
        local item = slot ~= keep and turtle.getItemDetail(slot)
        if item then
            local name = item.name:gsub("^[^:]+:", "")
            tally[name] = (tally[name] or 0) + item.count
        end
    end
    local parts = {}
    for name, count in pairs(tally) do parts[#parts + 1] = { name = name, count = count } end
    table.sort(parts, function(a, b) return a.count > b.count end)
    local text = {}
    for i = 1, math.min(12, #parts) do text[#text + 1] = parts[i].name .. " " .. parts[i].count end
    if #text > 0 then log.write("dumped: %s", table.concat(text, ", ")) end
    for _, slot in ipairs(SLOTS) do
        if slot ~= keep and turtle.getItemCount(slot) > 0 then
            turtle.select(slot)
            local detail = turtle.getItemDetail(slot)
            local counted = detail and not config.trash[detail.name]
            local base = detail and config.itemBase(detail.name)
            local waited = 0
            while turtle.getItemCount(slot) > 0 do
                local before = turtle.getItemCount(slot)
                if side.drop() then
                    local dropped = before - turtle.getItemCount(slot)
                    if counted and dropped > 0 then stats.mined[base] = (stats.mined[base] or 0) + dropped end
                elseif abort then
                    break
                else
                    if waited == 0 then
                        print("Ender chest is full, waiting...")
                        log.write("ender chest full")
                    end
                    sleep(5)
                    waited = waited + 1
                    if waited % 3 == 0 and checkIn and nav.active() then
                        statusPhase = "chest_full"
                        checkIn()
                        statusPhase = nil
                    end
                end
            end
        end
    end
end

local function isFuelName(name)
    if type(name) ~= "string" or name:find("_ore") then return false end
    return config.fuelItems[name] or name:find("coal") ~= nil
end

local function wrapChest(sideName)
    for _ = 1, 5 do
        local inventory = peripheral.wrap(PERIPHERAL_SIDES[sideName])
        if inventory and inventory.list then return inventory end
        sleep(0.2)
    end
end

local function firstFreeSlot()
    for _, slot in ipairs(SLOTS) do
        if turtle.getItemCount(slot) == 0 then return slot end
    end
end

local function moveToFront(inventory, name, list, size, fuelSlot)
    if list[1] then
        local free
        for slot = 2, size do
            if not list[slot] then
                free = slot
                break
            end
        end
        if not free then return false end
        local ok = pcall(inventory.pushItems, name, 1, nil, free)
        if not ok or inventory.list()[1] ~= nil then return false end
    end
    local ok, moved = pcall(inventory.pushItems, name, fuelSlot, nil, 1)
    return ok and type(moved) == "number" and moved > 0
end

local function takeFuel(sideName, target)
    if not FUEL_FROM_CHEST or unlimited() then return end
    target = math.min(target, turtle.getFuelLimit())
    local inventory = wrapChest(sideName)
    if not inventory then return end
    local name = PERIPHERAL_SIDES[sideName]
    local side = SIDES[sideName]
    for _ = 1, 4 do
        local before = turtle.getFuelLevel()
        if before >= target then return end
        local list, size = inventory.list(), inventory.size()
        local fuelSlot, stacksBefore = nil, 0
        for slot = 1, size do
            local item = list[slot]
            if item then
                if isFuelName(item.name) then
                    fuelSlot = slot
                    break
                end
                stacksBefore = stacksBefore + 1
            end
        end
        if not fuelSlot then return end
        local inFront = fuelSlot == 1 or moveToFront(inventory, name, list, size, fuelSlot)
        local sucks = inFront and 1 or stacksBefore + 1
        if sucks > freeSlots() then return end
        for _ = 1, sucks do
            local slot = firstFreeSlot()
            if not slot then break end
            turtle.select(slot)
            if not SUCK[sideName]() then break end
        end
        refuel(target)
        if type(before) == "number" and turtle.getFuelLevel() > before then
            stats.fuelTaken = stats.fuelTaken + (turtle.getFuelLevel() - before)
        end
        if not inFront then dump(side) end
        if turtle.getFuelLevel() <= before then return end
    end
end

local function placeChest(side)
    if side.detect() then return false end
    turtle.select(CHEST_SLOT)
    for _ = 1, 5 do
        if side.place() then return true end
        side.attack()
        sleep(0.5)
    end
    return false
end

local function rememberChest(sideName)
    if not nav.active() then return end
    nav.job().chestSide = sideName
    nav.save()
end

unload = function(keepTrash, fuelTarget, fuelOnly)
    if not hasChest() then slots.arrange() end
    if not hasChest() then
        print(("No ender chest in slot %d, cannot unload."):format(CHEST_SLOT))
        return false
    end
    unloading = true
    if not keepTrash then dropTrash() end
    local done = false
    local candidates = { "up", "down", "front", "up" }
    for i, name in ipairs(candidates) do
        local side = SIDES[name]
        if i == #candidates then clear(side) end
        rememberChest(name)
        if placeChest(side) then
            if not fuelOnly then dump(side) end
            takeFuel(name, fuelTarget or REFUEL_TARGET)
            turtle.select(CHEST_SLOT)
            side.dig()
            if not hasChest() then slots.arrange() end
            if not hasChest() then print("Warning: ender chest was not picked back up.") end
            stats.unloads = stats.unloads + 1
            done = true
        end
        rememberChest(nil)
        if done then break end
    end
    turtle.select(SLOTS[1])
    unloading = false
    if not done then print("Could not place ender chest.") end
    local free = freeSlots()
    if done and not fuelOnly and free == 0 then
        done = false
        print("Unloading freed no space.")
    end
    log.write("unload %s, fuel %s, free slots %d", done and "ok" or "failed", tostring(turtle.getFuelLevel()), free)
    return done
end

local function step(side, move, record, mustSucceed)
    ensureFuel()
    local digReason, moveReason
    for _ = 1, 30 do
        local cleared, reason = clear(side)
        if not cleared then digReason = reason end
        local moved, why = move(record)
        if moved then
            stats.moves = stats.moves + 1
            stepsSinceCheckIn = stepsSinceCheckIn + 1
            if checkIn and not unloading and stepsSinceCheckIn >= COMM_INTERVAL then checkIn() end
            return true
        end
        moveReason = why
        if turtle.getFuelLevel() == 0 then ensureFuel() end
        side.attack()
        sleep(0.2)
    end
    if moveReason and tostring(moveReason):lower():find("world border") then
        error({ border = true, message = "Reached the world border." }, 0)
    end
    if mustSucceed then
        local found, block = side.inspect()
        local parts = { found and type(block) == "table" and block.name or "no block" }
        if digReason then parts[#parts + 1] = "dig: " .. tostring(digReason) end
        if moveReason then parts[#parts + 1] = "move: " .. tostring(moveReason) end
        error("Path blocked (" .. table.concat(parts, ", ") .. "), stopping.", 0)
    end
    return false
end

local function stepForward(record, mustSucceed)
    return step(SIDES.front, nav.forward, record, mustSucceed)
end

local function stepVertical(dir, record, mustSucceed)
    return step(SIDES[dir], dir == "up" and nav.up or nav.down, record, mustSucceed)
end

local function isLineMode()
    return nav.active() and nav.job().mode == "line"
end

local function isEndless()
    if isLineMode() then return nav.job().lineLength == 0 end
    return branches == 0
end

local function homeCost()
    if isEndless() then return 2 * nav.veinDepth() + 5 end
    return math.abs(nav.x()) + math.abs(nav.y()) + math.abs(nav.z()) + 2 * nav.veinDepth() + 5
end

local function canAfford(extra)
    if unlimited() then return true end
    local needed = homeCost() + extra
    if turtle.getFuelLevel() < needed then refuel(needed + MIN_FUEL) end
    if turtle.getFuelLevel() < needed then tryFetchFuel(needed + MIN_FUEL) end
    return turtle.getFuelLevel() >= needed
end

local function undoMove()
    local entry = nav.lastVein()
    if not entry then return end
    if entry.kind == "u" then
        stepVertical("down", "pop", true)
    elseif entry.kind == "d" then
        stepVertical("up", "pop", true)
    else
        nav.face((entry.facing + 2) % 4)
        stepForward("pop", true)
    end
end

local function undoVein()
    while nav.veinDepth() > 0 do undoMove() end
end

local function vein()
    for _, dir in ipairs({ "up", "down" }) do
        local side = SIDES[dir]
        if veinBudget > 0 and isOre(side.inspect()) and canAfford(4) then
            veinBudget = veinBudget - 1
            if withinRange(dir) and clear(side) and stepVertical(dir, "push", false) then
                stats.ores = stats.ores + 1
                vein()
                undoMove()
            end
        end
    end
    local start = nav.facing()
    for i = 0, 3 do
        if veinBudget <= 0 then break end
        nav.face((start + i) % 4)
        if isOre(turtle.inspect()) and canAfford(4) then
            veinBudget = veinBudget - 1
            if clear(SIDES.front) and stepForward("push", false) then
                stats.ores = stats.ores + 1
                vein()
                undoMove()
            end
        end
    end
    nav.face(start)
end

local WORLD = { [0] = { 0, -1 }, [1] = { 1, 0 }, [2] = { 0, 1 }, [3] = { -1, 0 } }
local stepsSinceScan = 0
local scanFailures = 0
local scannerFailed = false
local scanLogged = false

local function navToWorld(rot, dx, dz)
    local forward, right = WORLD[rot], WORLD[(rot + 1) % 4]
    return dx * right[1] + dz * forward[1], dx * right[2] + dz * forward[2]
end

local function worldToNav(rot, wx, wz)
    local forward, right = WORLD[rot], WORLD[(rot + 1) % 4]
    return wx * right[1] + wz * right[2], wx * forward[1] + wz * forward[2]
end

local function tagged(tags, tag)
    if type(tags) ~= "table" then return false end
    if tags[tag] then return true end
    for _, value in ipairs(tags) do
        if value == tag then return true end
    end
    return false
end

local function isOreEntry(entry)
    local name = entry.name
    if type(name) ~= "string" then return false end
    if config.extraOres[name] or tagged(entry.tags, "c:ores") or tagged(entry.tags, "forge:ores") then return true end
    return name:find("_ore$") ~= nil
end

local function isScannerSide(side)
    return peripheral.hasType(side, "geo_scanner") or peripheral.hasType(side, "geoScanner")
end

local function normalize(blocks)
    local limit = SCAN_RADIUS + 1
    local minX, maxX, minY, maxY, minZ, maxZ
    local absolute = false
    for _, block in ipairs(blocks) do
        local x, y, z = block.x, block.y, block.z
        if type(x) == "number" and type(y) == "number" and type(z) == "number" then
            if math.abs(x) > limit or math.abs(y) > limit or math.abs(z) > limit then absolute = true end
            minX, maxX = math.min(minX or x, x), math.max(maxX or x, x)
            minY, maxY = math.min(minY or y, y), math.max(maxY or y, y)
            minZ, maxZ = math.min(minZ or z, z), math.max(maxZ or z, z)
        end
    end
    if not absolute then return blocks, false end
    local cx = math.floor((minX + maxX) / 2 + 0.5)
    local cy = math.floor((minY + maxY) / 2 + 0.5)
    local cz = math.floor((minZ + maxZ) / 2 + 0.5)
    local relative = {}
    for _, block in ipairs(blocks) do
        if type(block.x) == "number" then
            relative[#relative + 1] = { name = block.name, tags = block.tags, x = block.x - cx, y = block.y - cy, z = block.z - cz }
        end
    end
    return relative, true
end

local function scanOnce()
    local side = tools.pickaxeSide()
    if not tools.swap(side, SCANNER_SLOT) then return nil, "could not equip the scanner" end
    local blocks, reason
    if not isScannerSide(side) then
        reason = "no geo scanner peripheral on " .. side
    else
        local scanner = peripheral.wrap(side)
        local cost = 0
        if scanner.cost then
            local ok, value = pcall(scanner.cost, SCAN_RADIUS)
            if ok and type(value) == "number" then cost = value end
        end
        if not canAfford(cost + 4) then
            reason = ("not enough fuel for a scan (cost %d)"):format(cost)
        else
            local scanFn = scanner.scan or scanner.scanBlocks
            if not scanFn then
                reason = "scanner has neither scan nor scanBlocks"
            end
            for _ = 1, scanFn and 20 or 0 do
                local ok, result, err = pcall(scanFn, SCAN_RADIUS)
                if ok and type(result) == "table" then
                    blocks = result
                    break
                end
                reason = tostring(ok and err or result)
                sleep(0.5)
            end
        end
    end
    if not tools.swap(side, SCANNER_SLOT) then error("Could not re-equip the pickaxe.") end
    if blocks then
        local absolute
        blocks, absolute = normalize(blocks)
        if absolute then reason = "absolute coordinates converted" end
    end
    return blocks, reason
end

local function logScan(blocks, note, info)
    if scanLogged then return end
    scanLogged = true
    local file = fs.open("/scan.log", "w")
    file.writeLine("version " .. tostring(config.version))
    file.writeLine("blocks " .. #blocks .. ", note: " .. tostring(note))
    file.writeLine("calibration: " .. tostring(info))
    file.writeLine("nav position " .. nav.x() .. "," .. nav.y() .. "," .. nav.z() .. " facing " .. nav.facing())
    for i = 1, math.min(5, #blocks) do
        file.writeLine(textutils.serialize(blocks[i]))
    end
    file.close()
end

local function physicalWorldDir(blocks)
    for _, block in ipairs(blocks) do
        local f, r, x, z = block.f, block.r, block.x, block.z
        if type(f) == "number" and type(r) == "number" and type(x) == "number" and type(z) == "number" and (x ~= 0 or z ~= 0) then
            for dir = 0, 3 do
                local forward, right = WORLD[dir], WORLD[(dir + 1) % 4]
                if x == f * forward[1] + r * right[1] and z == f * forward[2] + r * right[2] then return dir end
            end
            return nil
        end
    end
    return nil
end

local function calibrate(blocks)
    local physical = physicalWorldDir(blocks)
    if physical and not nav.ambiguous() then return (physical - nav.facing()) % 4, "from f/r fields" end
    local solid = {}
    for _, block in ipairs(blocks) do
        if type(block.name) == "string" and not block.name:find("air") then
            solid[block.x .. "," .. block.y .. "," .. block.z] = true
        end
    end
    local x0, y0, z0 = nav.x(), nav.y(), nav.z()
    local cells = nav.visitedCells()
    local scores = {}
    local checkedCells = 0
    for rot = 0, 3 do
        local bad, checked = 0, 0
        for _, cell in ipairs(cells) do
            local dx, dy, dz = cell.x - x0, cell.y - y0, cell.z - z0
            local near = math.abs(dx) <= SCAN_RADIUS and math.abs(dy) <= SCAN_RADIUS and math.abs(dz) <= SCAN_RADIUS
            if near and (dx ~= 0 or dz ~= 0) then
                local wx, wz = navToWorld(rot, dx, dz)
                checked = checked + 1
                if solid[wx .. "," .. dy .. "," .. wz] then bad = bad + 1 end
            end
        end
        checkedCells = checked
        scores[rot] = bad
    end
    if checkedCells < 3 then return nil, "tunnel too short yet", true end
    local text = ("scores %d %d %d %d"):format(scores[0], scores[1], scores[2], scores[3])
    local best
    for rot = 0, 3 do
        if best == nil or scores[rot] < scores[best] then best = rot end
    end
    for rot = 0, 3 do
        if rot ~= best and scores[rot] < scores[best] + 3 then return nil, text end
    end
    if scores[best] > 1 then return nil, text end
    return best, text
end

local function inTunnelPlan(x, y, z)
    if isLineMode() then return x == 0 and y == 0 and z > nav.z() end
    if y < -1 or y > 1 then return false end
    if branches ~= 0 and z > branches * spacing then return false end
    if x == 0 and z >= 0 then return true end
    return z > 0 and z % spacing == 0 and math.abs(x) <= branchLength
end

local function travelTo(tx, ty, tz, record, mustSucceed)
    local function affordable()
        return mustSucceed or canAfford(4)
    end
    while nav.y() ~= ty do
        if not affordable() or not stepVertical(nav.y() < ty and "up" or "down", record, mustSucceed) then return false end
    end
    while nav.x() ~= tx do
        nav.face(nav.x() < tx and 1 or 3)
        if not affordable() or not stepForward(record, mustSucceed) then return false end
    end
    while nav.z() ~= tz do
        nav.face(nav.z() < tz and 0 or 2)
        if not affordable() or not stepForward(record, mustSucceed) then return false end
    end
    return true
end

local function returnToLine(minZ)
    travelTo(0, 0, math.max(minZ, nav.z()), nil, true)
    nav.face(0)
end

local function scanFailed(reason)
    scanFailures = scanFailures + 1
    print("Scan problem: " .. tostring(reason))
    log.write("scan problem %d: %s", scanFailures, tostring(reason))
    if scanFailures >= 3 then
        scannerFailed = true
        print("Geo scanner off for this run, checking walls instead. See /scan.log")
    end
end

local function geoScan()
    local job = nav.job()
    local blocks, note = scanOnce()
    if not blocks then
        scanFailed(note)
        return
    end
    if not job.worldRot then
        local rot, info, tooEarly = calibrate(blocks)
        logScan(blocks, note, info)
        log.write("calibration at %d,%d,%d: %s, %s", nav.x(), nav.y(), nav.z(), tostring(rot), tostring(info))
        if not rot then
            if not tooEarly then scanFailed("calibration failed, " .. tostring(info)) end
            return
        end
        job.worldRot = rot
        nav.save()
        print("Geo scanner calibrated.")
    end
    scanFailures = 0
    stats.scans = stats.scans + 1
    job.lastScanZ = nav.z()
    nav.save()

    local x0, y0, z0 = nav.x(), nav.y(), nav.z()
    local targets = {}
    local seenOres = config.loadSeenOres()
    for _, block in ipairs(blocks) do
        local ore = isOreEntry(block)
        if ore then
            local base = config.oreBase(block.name)
            seenOres[base] = (seenOres[base] or 0) + 1
        end
        if ore and (not TARGETS or TARGETS[config.oreBase(block.name)]) and (block.x ~= 0 or block.y ~= 0 or block.z ~= 0) then
            local dx, dz = worldToNav(job.worldRot, block.x, block.z)
            local tx, ty, tz = x0 + dx, y0 + block.y, z0 + dz
            if math.abs(ty) <= Y_RANGE and not inTunnelPlan(tx, ty, tz) then
                targets[#targets + 1] = { x = tx, y = ty, z = tz }
            end
        end
    end
    config.saveSeenOres(seenOres)
    log.write("scan at %d,%d,%d: %d blocks, %d ore targets%s", x0, y0, z0, #blocks, #targets,
        TARGETS and (" (" .. config.get("targets") .. ")") or "")
    if #targets == 0 then return end

    local facing = nav.facing()
    local line = isLineMode()
    local travelled = 0
    job.excursion = { x = x0, y = y0, z = z0, facing = facing }
    nav.save()
    while #targets > 0 and not abort do
        local bestIndex, bestDistance
        for i, target in ipairs(targets) do
            local distance = math.abs(target.x - nav.x()) + math.abs(target.y - nav.y()) + math.abs(target.z - nav.z())
            if not bestDistance or distance < bestDistance then
                bestIndex, bestDistance = i, distance
            end
        end
        local target = table.remove(targets, bestIndex)
        local used = line and travelled or nav.veinDepth()
        if used + bestDistance > SCAN_BUDGET then break end
        if not canAfford(2 * bestDistance + 4) then break end
        if not travelTo(target.x, target.y, target.z, nil, false) then break end
        stats.ores = stats.ores + 1
        travelled = travelled + bestDistance
    end
    if line then
        returnToLine(z0)
    else
        travelTo(x0, y0, z0, nil, true)
        nav.face(facing)
    end
    job.excursion = nil
    nav.save()
    log.write("excursion done: %d moves out, %d targets left", travelled, #targets)
end

local function status(override)
    local job = nav.job()
    return {
        type = "status",
        id = os.getComputerID(),
        label = os.getComputerLabel(),
        phase = override or statusPhase or job.phase,
        branch = job.mode == "line" and nav.z() or (job.branches == 0 and job.branch or math.min(job.branch, job.branches)),
        branches = job.mode == "line" and job.lineLength or job.branches,
        mode = job.mode or "branch",
        x = nav.x(),
        y = nav.y(),
        z = nav.z(),
        position = nav.z(),
        fuel = turtle.getFuelLevel(),
        fuelLimit = turtle.getFuelLimit(),
        freeSlots = freeSlots(),
        chest = hasChest(),
        scanner = hasScanner and true or false,
        targets = config.get("targets"),
        world = pos.fromNav(job.startPos, nav.x(), nav.y(), nav.z(), nav.facing()),
        stats = {
            moves = stats.moves,
            ores = stats.ores,
            scans = stats.scans,
            unloads = stats.unloads,
            fuelTaken = stats.fuelTaken,
            mined = stats.mined,
            minutes = math.floor((os.clock() - stats.started) / 60),
        },
        version = config.version,
    }
end

checkIn = function()
    stepsSinceCheckIn = 0
    if not hasComms then return end
    for _, command in ipairs(comms.checkIn(status)) do
        if command == "stop" or command == "update" then
            abort = true
            stopRequested = true
            if command == "update" then updateRequested = true end
            print("Received " .. command .. " command.")
            log.write("remote %s at %d,%d,%d", command, nav.x(), nav.y(), nav.z())
        elseif command == "home" then
            abort = true
            nav.job().phase = "returning"
            nav.save()
            print("Received home command.")
        elseif command == "unload" then
            unload()
        elseif command == "refuel" then
            local before = turtle.getFuelLevel()
            local target = unlimited() and 0 or turtle.getFuelLimit()
            refuel(target)
            lastFetchFail = -math.huge
            if not unlimited() and turtle.getFuelLevel() < target then tryFetchFuel(target) end
            log.write("remote refuel %s -> %s", tostring(before), tostring(turtle.getFuelLevel()))
        end
    end
end

local function waitForFuel(extra)
    local job = nav.job()
    job.phase = "waiting"
    nav.save()
    print("Out of fuel, waiting here. Put fuel into the inventory.")
    log.write("waiting for fuel at %d,%d,%d (fuel %s)", nav.x(), nav.y(), nav.z(), tostring(turtle.getFuelLevel()))
    while not abort and not canAfford(extra) do
        checkIn()
        if not abort then waitForInventory(30) end
    end
    if not abort then
        job.phase = "mining"
        nav.save()
        print("Fuel received, continuing.")
    end
end

local function mineStep()
    if not canAfford(2) then
        if isEndless() then
            waitForFuel(2)
            if abort then return end
        else
            abort = true
            nav.job().phase = "returning"
            nav.save()
            print("Fuel low, returning to start.")
            return
        end
    end
    ensureSpace(4)
    stepForward(nil, true)
    local scanning = hasScanner and not scannerFailed
    for _, dir in ipairs({ "up", "down" }) do
        local side = SIDES[dir]
        local ore = VEIN and not scanning and isOre(side.inspect())
        clear(side)
        if ore then
            veinBudget = VEIN_LIMIT
            if withinRange(dir) and stepVertical(dir, "push", false) then
                stats.ores = stats.ores + 1
                vein()
                undoMove()
            end
        end
    end
    if VEIN and not scanning then
        veinBudget = VEIN_LIMIT
        vein()
    end
    if scanning then
        stepsSinceScan = stepsSinceScan + 1
        local interval = nav.job().worldRot and SCAN_INTERVAL or 4
        if stepsSinceScan >= interval then
            stepsSinceScan = 0
            geoScan()
        end
    end
end

local function lineWallCheck()
    if not VEIN then return end
    for _, dir in ipairs({ "up", "down" }) do
        local side = SIDES[dir]
        if isOre(side.inspect()) then
            veinBudget = VEIN_LIMIT
            if withinRange(dir) and clear(side) and stepVertical(dir, "push", false) then
                stats.ores = stats.ores + 1
                vein()
                undoMove()
            end
        end
    end
    veinBudget = VEIN_LIMIT
    vein()
end

local function lineStep()
    if not canAfford(2) then
        if isEndless() then
            waitForFuel(2)
            if abort then return end
        else
            abort = true
            nav.job().phase = "returning"
            nav.save()
            print("Fuel low, returning to start.")
            return
        end
    end
    ensureSpace(4)
    nav.face(0)
    stepForward(nil, true)
    local job = nav.job()
    if hasScanner and not scannerFailed then
        local interval = job.worldRot and SCAN_INTERVAL or 4
        if nav.z() - (job.lastScanZ or 0) >= interval then geoScan() end
    else
        lineWallCheck()
    end
end

local function goToY(target)
    while nav.y() < target do stepVertical("up", nil, true) end
    while nav.y() > target do stepVertical("down", nil, true) end
end

local function goToX(target)
    if nav.x() == target then return end
    nav.face(nav.x() > target and 3 or 1)
    while nav.x() ~= target do stepForward(nil, true) end
end

local function goToZ(target)
    if nav.z() == target then return end
    nav.face(nav.z() > target and 2 or 0)
    while nav.z() ~= target do stepForward(nil, true) end
end

local function goHome()
    undoVein()
    goToY(0)
    goToX(0)
    goToZ(0)
    nav.face(0)
end

local function mineBranchSide(side)
    local job = nav.job()
    job.side = side
    nav.save()
    nav.face(side)
    local sign = side == 1 and 1 or -1
    while not abort and nav.x() * sign < branchLength do mineStep() end
    goToX(0)
end

local function branch()
    local job = nav.job()
    if job.side ~= 1 then mineBranchSide(3) end
    if not abort then mineBranchSide(1) end
    if not abort then job.branch = job.branch + 1 end
    job.side = nil
    nav.save()
    nav.face(0)
end

local function hasFuelFor(moves)
    if unlimited() then return true end
    refuel(moves + MIN_FUEL)
    if turtle.getFuelLevel() < moves then tryFetchFuel(moves + MIN_FUEL) end
    return turtle.getFuelLevel() >= moves
end

local function branchText(b)
    if branches == 0 then return ("%d (endless)"):format(b) end
    return ("%d/%d"):format(math.min(b, branches), branches)
end

logProgress = function()
    log.write("progress z=%d moves=%d scans=%d ores=%d unloads=%d fuel=%s fuelFromChest=%d time=%dmin",
        nav.z(), stats.moves, stats.scans, stats.ores, stats.unloads, tostring(turtle.getFuelLevel()),
        stats.fuelTaken, math.floor((os.clock() - stats.started) / 60))
end

local function shiftAside(side)
    nav.face(side)
    for _ = 1, LINE_GAP do
        if not canAfford(2) then
            waitForFuel(2)
            if abort then return false end
        end
        if abort then return false end
        ensureSpace(4)
        nav.face(side)
        stepForward(nil, true)
    end
    return true
end

local function nextLine()
    local job = nav.job()
    undoVein()
    if job.excursion then
        travelTo(job.excursion.x, job.excursion.y, job.excursion.z, nil, true)
        job.excursion = nil
    end
    goToY(0)
    goToX(0)
    for _, side in ipairs(job.shiftSide and { job.shiftSide } or { 1, 3 }) do
        local ok, err = pcall(shiftAside, side)
        if ok and err then
            nav.face(2)
            local newJob = {}
            for key, value in pairs(job) do newJob[key] = value end
            newJob.startPos = job.startPos and pos.fromNav(job.startPos, nav.x(), nav.y(), nav.z(), nav.facing()) or nil
            newJob.worldRot = job.worldRot and (job.worldRot + 2) % 4 or nil
            newJob.shiftSide = side == 1 and 3 or 1
            newJob.lines = (job.lines or 1) + 1
            newJob.lastScanZ = nil
            newJob.excursion = nil
            nav.start(newJob)
            if newJob.startPos then pos.set(newJob.startPos) end
            return true
        end
        if abort then return false end
        if not (type(err) == "table" and err.border) then error(err, 0) end
        log.write("world border to the %s of the line", side == 1 and "right" or "left")
        goToX(0)
    end
    return false
end

local function mineLine()
    local job = nav.job()
    returnToLine(nav.z())
    local lastReport = nav.z()
    while not abort and (job.lineLength == 0 or nav.z() < job.lineLength) do
        local ok, err = pcall(lineStep)
        if not ok then
            if type(err) == "table" and err.border then
                if not isEndless() then
                    log.write("reached the world border at z=%d, line done", nav.z())
                    print("World border reached, line done, returning to start.")
                    break
                end
                log.write("reached the world border at z=%d, moving %d blocks aside for a new line", nav.z(), LINE_GAP)
                print("World border reached, starting a new line next to this one.")
                if not nextLine() then
                    if not abort then
                        log.write("no room for a new line at the world border, line done")
                        print("No room for a new line, returning to start.")
                    end
                    break
                end
                job = nav.job()
                lastReport = 0
                log.write("line %d started at %s", job.lines, job.startPos and pos.text(job.startPos) or "unknown position")
                logProgress()
                if hasScanner and not scannerFailed then
                    local scanned, scanErr = pcall(geoScan)
                    if not scanned and not (type(scanErr) == "table" and scanErr.border) then error(scanErr, 0) end
                    returnToLine(0)
                end
            else
                error(err, 0)
            end
        end
        if nav.z() - lastReport >= 64 then
            lastReport = nav.z()
            print(("Line at %d, fuel: %s"):format(nav.z(), tostring(turtle.getFuelLevel())))
            logProgress()
        end
    end
end

local function mine()
    local job = nav.job()
    local b = math.max(job.branch, 1)
    while not abort and (branches == 0 or b <= branches) do
        local target = b * spacing
        if job.side == nil then
            if branches == 0 then
                local needed = spacing + 4 * branchLength + VEIN_RESERVE
                if not canAfford(needed) then waitForFuel(needed) end
                if abort then break end
            else
                local needed = (target - nav.z()) + 4 * branchLength + target + VEIN_RESERVE
                if not hasFuelFor(needed) then
                    print("Not enough fuel for the next branch, returning to start.")
                    break
                end
            end
        end
        job.branch = b
        nav.save()
        if job.side == nil then
            nav.face(0)
            while not abort and nav.z() < target do mineStep() end
        end
        if not abort then
            branch()
            if not abort then
                print(("Branch %s done, fuel: %s"):format(branchText(b), tostring(turtle.getFuelLevel())))
                logProgress()
            end
            checkIn()
        end
        b = b + 1
    end
end

if mode == "unload" then
    unload(true)
    return
end

if mode == "fuel" then
    local before = turtle.getFuelLevel()
    local target = unlimited() and 0 or turtle.getFuelLimit()
    refuel(target)
    if not unlimited() and turtle.getFuelLevel() < target and FUEL_FROM_CHEST then
        unload(true, target, true)
    end
    print(("Fuel: %s -> %s"):format(tostring(before), tostring(turtle.getFuelLevel())))
    log.write("refuel %s -> %s", tostring(before), tostring(turtle.getFuelLevel()))
    return
end

local _, blocked = slots.check()
if blocked then
    print("No pickaxe equipped, cannot mine.")
    return
end

local function recoverChest()
    local job = nav.job()
    local sideName = job.chestSide
    if not sideName then return end
    local side = SIDES[sideName]
    local ok, data = side.inspect()
    if ok and data.name == config.chestItem then
        turtle.select(CHEST_SLOT)
        side.dig()
        slots.arrange()
    end
    job.chestSide = nil
    nav.save()
end

local NAV_DX = { [0] = 0, [1] = 1, [2] = 0, [3] = -1 }
local NAV_DZ = { [0] = 1, [1] = 0, [2] = -1, [3] = 0 }

local function scannedNames()
    local rot = nav.job().worldRot
    if not hasScanner or scannerFailed or rot == nil then return nil end
    local blocks = scanOnce()
    if not blocks then return nil end
    local physical = physicalWorldDir(blocks)
    if physical then
        local actual = (physical - rot) % 4
        if nav.filterFacing(function(facing) return facing == actual end) then return nil end
    end
    local names = {}
    for _, block in ipairs(blocks) do
        if type(block.name) == "string" and not block.name:find("air") then
            names[block.x .. "," .. block.y .. "," .. block.z] = block.name
        end
    end
    local x0, y0, z0 = nav.x(), nav.y(), nav.z()
    return function(facing)
        local dx = nav.x() - x0 + NAV_DX[facing]
        local dz = nav.z() - z0 + NAV_DZ[facing]
        local wx, wz = navToWorld(rot, dx, dz)
        return names[wx .. "," .. (nav.y() - y0) .. "," .. wz] or "air"
    end
end

local function frontName()
    local ok, data = turtle.inspect()
    if not ok or type(data) ~= "table" or type(data.name) ~= "string" or data.name:find("air") then return "air" end
    return data.name
end

local function resolveFacing()
    local predicted = nav.ambiguous() and scannedNames() or nil
    local tried = {}
    while true do
        for _ = 1, 4 do
            if not nav.ambiguous() then return true end
            if predicted then
                local observed = frontName()
                if not nav.filterFacing(function(facing) return predicted(facing) == observed end) then return false end
            end
            if not nav.observeFront(turtle.detect()) then return false end
            if not nav.ambiguous() then return true end
            nav.turnRight()
        end
        tried[nav.x() .. "," .. nav.y() .. "," .. nav.z()] = true
        local entry = nav.lastVein()
        if entry then
            if entry.kind == "f" then return false end
            undoMove()
        else
            local nextDir
            for _, dir in ipairs({ "up", "down" }) do
                local y = nav.y() + (dir == "up" and 1 or -1)
                if not nextDir and nav.isVisited(nav.x(), y, nav.z()) and not tried[nav.x() .. "," .. y .. "," .. nav.z()] then
                    nextDir = dir
                end
            end
            if not nextDir and nav.y() ~= 0 then nextDir = nav.y() < 0 and "up" or "down" end
            if not nextDir or not stepVertical(nextDir, nil, false) then return false end
        end
    end
end

if mode == "resume" then
    local loaded, reason = nav.load()
    if not loaded then
        print(reason or "No saved run to resume.")
        return
    end
    local job = nav.job()
    job.halted = nil
    nav.save()
    branches, branchLength, spacing = job.branches, job.length, job.spacing
    if job.mode == "line" then
        print(("Resuming geo line at x=%d y=%d z=%d."):format(nav.x(), nav.y(), nav.z()))
    else
        print(("Resuming at x=%d y=%d z=%d, branch %s."):format(nav.x(), nav.y(), nav.z(), branchText(job.branch)))
    end
    log.write("resume at %d,%d,%d facing %d, phase %s, mode %s", nav.x(), nav.y(), nav.z(), nav.facing(), tostring(job.phase), tostring(job.mode))
    recoverChest()
    if not resolveFacing() then
        log.write("resume stopped: facing could not be resolved")
        job.halted = true
        nav.save()
        print("Could not work out which way the turtle is facing. Resume stopped.")
        return
    end
    undoVein()
    if job.excursion then
        travelTo(job.excursion.x, job.excursion.y, job.excursion.z, nil, true)
        nav.face(job.excursion.facing)
        job.excursion = nil
        nav.save()
    end
    goToY(0)
    if job.phase == "waiting" then job.phase = "mining" end
    if job.phase == "mining" and job.mode ~= "line" then
        clear(SIDES.up)
        clear(SIDES.down)
    end
else
    branches = tonumber(args[1]) or config.get("branches")
    branchLength = tonumber(args[2]) or config.get("length")
    spacing = config.get("spacing")
    nav.start({
        phase = "mining",
        branch = 0,
        branches = branches,
        length = branchLength,
        spacing = spacing,
        mode = (hasScanner and config.get("pattern") == "line") and "line" or "branch",
        startPos = pos.get(),
        lineLength = config.get("geoLength"),
    })
end

if not hasChest() then print("Warning: no ender chest found.") end
if hasScanner then print("Geo scanner found, scanning for ores.") end
if hasComms then
    print("Modem found, remote control enabled.")
else
    print("No wireless modem found, remote control disabled.")
end

if isLineMode() then
    local length = nav.job().lineLength
    print(length == 0 and "Geo mode: endless straight line." or ("Geo mode: straight line of %d blocks."):format(length))
elseif branches == 0 then
    print("Endless mode: mining until stopped, waits in place when out of fuel.")
end
local totalMoves = isLineMode() and 2 * math.max(nav.job().lineLength, 64) or math.max(branches, 1) * (2 * spacing + 4 * branchLength)
if mode ~= "resume" and not unlimited() and turtle.getFuelLevel() < totalMoves then
    print(("Warning: full run needs about %d fuel, have %d."):format(totalMoves, turtle.getFuelLevel()))
end

log.write("start v%s mode=%s args=%s scanner=%s modem=%s chest=%s fuel=%s", tostring(config.version), tostring(mode), tostring(args[1]), tostring(hasScanner), tostring(hasComms), tostring(hasChest()), tostring(turtle.getFuelLevel()))
if nav.active() then
    local job = nav.job()
    log.write("job: pattern=%s branches=%s length=%s spacing=%s lineLength=%s", tostring(job.mode), tostring(job.branches), tostring(job.length), tostring(job.spacing), tostring(job.lineLength))
end

local function run()
    ensureFuel()
    local job = nav.job()
    if job.phase == "mining" then
        if mode ~= "resume" and job.mode ~= "line" then
            clear(SIDES.up)
            clear(SIDES.down)
        end
        checkIn()
        if mode == "resume" and job.mode == "line" then
            travelTo(0, 0, math.max(0, job.lastScanZ or nav.z()), nil, true)
            nav.face(0)
        end
        if hasScanner and (mode ~= "resume" or job.mode == "line") then geoScan() end
        if job.mode == "line" then mineLine() else mine() end
        job = nav.job()
        if stopRequested then
            if job.startPos then pos.set(pos.fromNav(job.startPos, nav.x(), nav.y(), nav.z(), nav.facing())) end
            job.halted = not updateRequested or nil
            nav.save()
            log.write("stopped by remote at %d,%d,%d", nav.x(), nav.y(), nav.z())
            logProgress()
            if not updateRequested then print("Stopped. Use resume or home to continue.") end
            return
        end
        job.phase = "returning"
        nav.save()
    end
    goHome()
    unload()
    job.phase = "done"
    nav.save()
    checkIn()
    if job.startPos then pos.set(job.startPos) end
    logProgress()
    nav.clear()
    log.write("done")
    print("Done.")
end

local ok, err = pcall(run)
if not ok and type(err) == "table" then err = err.message or "error" end
if ok and updateRequested then
    print("Updating, the run continues after the reboot.")
    pcall(loadfile("/update.lua"), true)
    sleep(1)
    os.reboot()
end
if not ok then
    local where = ""
    if nav.active() then
        local job = nav.job()
        local found, world = false, nil
        if job.startPos then found, world = pcall(pos.fromNav, job.startPos, nav.x(), nav.y(), nav.z(), nav.facing()) end
        if found and type(world) == "table" then where = (" at world %s %s %s"):format(tostring(world.x), tostring(world.y), tostring(world.z)) end
    end
    log.write("stopped with error%s: %s", where, tostring(err))
    if nav.active() then
        nav.job().halted = true
        nav.save()
    end
    error(err, 0)
end
