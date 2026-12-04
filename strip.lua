local config = dofile("/config.lua")
local comms = dofile("/comms.lua")
local slots = dofile("/slots.lua")
local nav = dofile("/nav.lua")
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

local branches, branchLength, spacing

local hasComms = comms.init()

local SLOTS = {}
for slot = 1, 16 do
    if slot ~= CHEST_SLOT and not (hasComms and slot == MODEM_SLOT) then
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

local function ensureFuel()
    if unlimited() or turtle.getFuelLevel() >= math.max(MIN_FUEL, 1) then return end
    refuel(REFUEL_TARGET)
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
        if not side.dig() then return false end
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
    for _, slot in ipairs(SLOTS) do
        if slot ~= keep and turtle.getItemCount(slot) > 0 then
            turtle.select(slot)
            while turtle.getItemCount(slot) > 0 do
                if not side.drop() then
                    print("Ender chest is full, waiting...")
                    sleep(5)
                end
            end
        end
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

unload = function(keepTrash)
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
            dump(side)
            turtle.select(CHEST_SLOT)
            side.dig()
            if not hasChest() then slots.arrange() end
            if not hasChest() then print("Warning: ender chest was not picked back up.") end
            done = true
        end
        rememberChest(nil)
        if done then break end
    end
    turtle.select(SLOTS[1])
    unloading = false
    if not done then print("Could not place ender chest.") end
    return done
end

local function step(side, move, record, mustSucceed)
    ensureFuel()
    for _ = 1, 30 do
        clear(side)
        if move(record) then return true end
        if turtle.getFuelLevel() == 0 then ensureFuel() end
        side.attack()
        sleep(0.2)
    end
    if mustSucceed then error("Path blocked, stopping.") end
    return false
end

local function stepForward(record, mustSucceed)
    return step(SIDES.front, nav.forward, record, mustSucceed)
end

local function stepVertical(dir, record, mustSucceed)
    return step(SIDES[dir], dir == "up" and nav.up or nav.down, record, mustSucceed)
end

local function homeCost()
    if branches == 0 then return 2 * nav.veinDepth() + 5 end
    return math.abs(nav.x()) + math.abs(nav.y()) + math.abs(nav.z()) + 2 * nav.veinDepth() + 5
end

local function canAfford(extra)
    if unlimited() then return true end
    local needed = homeCost() + extra
    if turtle.getFuelLevel() < needed then refuel(needed + MIN_FUEL) end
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
            if clear(side) and stepVertical(dir, "push", false) then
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
                vein()
                undoMove()
            end
        end
    end
    nav.face(start)
end

local function status(override)
    local job = nav.job()
    return {
        type = "status",
        id = os.getComputerID(),
        label = os.getComputerLabel(),
        phase = override or job.phase,
        branch = job.branches == 0 and job.branch or math.min(job.branch, job.branches),
        branches = job.branches,
        x = nav.x(),
        y = nav.y(),
        z = nav.z(),
        position = nav.z(),
        fuel = turtle.getFuelLevel(),
        freeSlots = freeSlots(),
        chest = hasChest(),
    }
end

local function checkIn()
    stepsSinceCheckIn = 0
    if not hasComms then return end
    for _, command in ipairs(comms.checkIn(status)) do
        if command == "home" then
            abort = true
            nav.job().phase = "returning"
            nav.save()
            print("Received home command.")
        elseif command == "unload" then
            unload()
        end
    end
end

local function waitForFuel(extra)
    local job = nav.job()
    job.phase = "waiting"
    nav.save()
    print("Out of fuel, waiting here. Put fuel into the inventory.")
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
        if branches == 0 then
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
    for _, dir in ipairs({ "up", "down" }) do
        local side = SIDES[dir]
        local ore = VEIN and isOre(side.inspect())
        clear(side)
        if ore then
            veinBudget = VEIN_LIMIT
            if stepVertical(dir, "push", false) then
                vein()
                undoMove()
            end
        end
    end
    if VEIN then
        veinBudget = VEIN_LIMIT
        vein()
    end
    stepsSinceCheckIn = stepsSinceCheckIn + 1
    if stepsSinceCheckIn >= COMM_INTERVAL then checkIn() end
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
    return turtle.getFuelLevel() >= moves
end

local function branchText(b)
    if branches == 0 then return ("%d (endless)"):format(b) end
    return ("%d/%d"):format(math.min(b, branches), branches)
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

local function resolveFacing()
    while true do
        for _ = 1, 4 do
            if not nav.ambiguous() then return true end
            if not nav.observeFront(turtle.detect()) then return false end
            if not nav.ambiguous() then return true end
            nav.turnRight()
        end
        local entry = nav.lastVein()
        if not entry or entry.kind == "f" then return false end
        undoMove()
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
    print(("Resuming at x=%d y=%d z=%d, branch %s."):format(nav.x(), nav.y(), nav.z(), branchText(job.branch)))
    recoverChest()
    if not resolveFacing() then
        job.halted = true
        nav.save()
        print("Could not work out which way the turtle is facing. Resume stopped.")
        return
    end
    undoVein()
    goToY(0)
    if job.phase == "waiting" then job.phase = "mining" end
    if job.phase == "mining" then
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
    })
end

if not hasChest() then print("Warning: no ender chest found.") end
if hasComms then
    print("Modem found, remote control enabled.")
else
    print("No wireless modem found, remote control disabled.")
end

if branches == 0 then print("Endless mode: mining until stopped, waits in place when out of fuel.") end
local totalMoves = math.max(branches, 1) * (2 * spacing + 4 * branchLength)
if mode ~= "resume" and not unlimited() and turtle.getFuelLevel() < totalMoves then
    print(("Warning: full run needs about %d fuel, have %d."):format(totalMoves, turtle.getFuelLevel()))
end

local function run()
    ensureFuel()
    local job = nav.job()
    if job.phase == "mining" then
        if mode ~= "resume" then
            clear(SIDES.up)
            clear(SIDES.down)
        end
        checkIn()
        mine()
        job.phase = "returning"
        nav.save()
    end
    goHome()
    unload()
    job.phase = "done"
    nav.save()
    checkIn()
    nav.clear()
    print("Done.")
end

local ok, err = pcall(run)
if not ok then
    if nav.active() then
        nav.job().halted = true
        nav.save()
    end
    error(err, 0)
end
