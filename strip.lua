local config = dofile("/config.lua")
local args = { ... }

local branches = tonumber(args[1]) or config.get("branches")
local branchLength = tonumber(args[2]) or config.get("length")
local spacing = config.get("spacing")
local CHEST_SLOT = config.get("chestSlot")
local MIN_FUEL = config.get("minFuel")
local REFUEL_TARGET = math.max(MIN_FUEL, config.get("refuelTarget"))

local SLOTS = {}
for slot = 1, 16 do
    if slot ~= CHEST_SLOT then SLOTS[#SLOTS + 1] = slot end
end

local SIDES = {
    front = { detect = turtle.detect, dig = turtle.dig, place = turtle.place, drop = turtle.drop, attack = turtle.attack },
    up = { detect = turtle.detectUp, dig = turtle.digUp, place = turtle.placeUp, drop = turtle.dropUp, attack = turtle.attackUp },
    down = { detect = turtle.detectDown, dig = turtle.digDown, place = turtle.placeDown, drop = turtle.dropDown, attack = turtle.attackDown },
}

local unloading = false
local unload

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
    local item = turtle.getItemDetail(CHEST_SLOT)
    return item ~= nil and item.name == config.chestItem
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

unload = function()
    if not hasChest() then
        print(("No ender chest in slot %d, cannot unload."):format(CHEST_SLOT))
        return false
    end
    unloading = true
    local done = false
    local candidates = { "up", "down", "front", "up" }
    for i, name in ipairs(candidates) do
        local side = SIDES[name]
        if i == #candidates then clear(side) end
        if placeChest(side) then
            dump(side)
            turtle.select(CHEST_SLOT)
            side.dig()
            if not hasChest() then print("Warning: ender chest was not picked back up.") end
            done = true
            break
        end
    end
    turtle.select(SLOTS[1])
    unloading = false
    if not done then print("Could not place ender chest.") end
    return done
end

local function forward()
    ensureFuel()
    for _ = 1, 30 do
        clear(SIDES.front)
        if turtle.forward() then return true end
        if turtle.getFuelLevel() == 0 then ensureFuel() end
        turtle.attack()
        sleep(0.2)
    end
    error("Path blocked, stopping.")
end

local function mineStep()
    ensureSpace(4)
    forward()
    clear(SIDES.up)
    clear(SIDES.down)
end

local function turnAround()
    turtle.turnLeft()
    turtle.turnLeft()
end

local function branch()
    turtle.turnLeft()
    for _ = 1, branchLength do mineStep() end
    turnAround()
    for _ = 1, branchLength do forward() end
    for _ = 1, branchLength do mineStep() end
    turnAround()
    for _ = 1, branchLength do forward() end
    turtle.turnRight()
end

if args[1] == "unload" then
    unload()
    return
end

if not hasChest() then
    print(("Warning: no ender chest in slot %d."):format(CHEST_SLOT))
end

local function hasFuelFor(moves)
    if unlimited() then return true end
    refuel(moves + MIN_FUEL)
    return turtle.getFuelLevel() >= moves
end

local totalMoves = branches * (2 * spacing + 4 * branchLength)
if not unlimited() and turtle.getFuelLevel() < totalMoves then
    print(("Warning: full run needs about %d fuel, have %d."):format(totalMoves, turtle.getFuelLevel()))
end

ensureFuel()
clear(SIDES.up)
clear(SIDES.down)

local mainPos = 0

for b = 1, branches do
    local needed = spacing + 4 * branchLength + mainPos + spacing
    if not hasFuelFor(needed) then
        print("Not enough fuel for the next branch, returning to start.")
        break
    end
    for _ = 1, spacing do mineStep() end
    mainPos = mainPos + spacing
    branch()
    print(("Branch %d/%d done, fuel: %s"):format(b, branches, tostring(turtle.getFuelLevel())))
end

turnAround()
for _ = 1, mainPos do forward() end
turnAround()
unload()
print("Done.")
