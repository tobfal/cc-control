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

local function unlimited()
    return turtle.getFuelLevel() == "unlimited"
end

local function refuel(target)
    if unlimited() then return end
    for _, slot in ipairs(SLOTS) do
        if turtle.getFuelLevel() >= target then break end
        if turtle.getItemCount(slot) > 0 then
            turtle.select(slot)
            while turtle.getFuelLevel() < target and turtle.refuel(1) do end
        end
    end
    turtle.select(SLOTS[1])
end

local function ensureFuel()
    if unlimited() or turtle.getFuelLevel() >= MIN_FUEL then return end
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

local function clear(detect, dig)
    while detect() do
        if not dig() then return false end
        sleep(0.3)
    end
    return true
end

local function clearFront() return clear(turtle.detect, turtle.dig) end
local function clearUp() return clear(turtle.detectUp, turtle.digUp) end
local function clearDown() return clear(turtle.detectDown, turtle.digDown) end

local function unload()
    if turtle.getItemCount(CHEST_SLOT) == 0 then
        print(("No ender chest in slot %d, cannot unload."):format(CHEST_SLOT))
        return false
    end
    turtle.select(SLOTS[1])
    clearUp()
    turtle.select(CHEST_SLOT)
    if not turtle.placeUp() then
        print("Could not place ender chest.")
        turtle.select(SLOTS[1])
        return false
    end
    refuel(REFUEL_TARGET)
    local keptFuel = false
    for _, slot in ipairs(SLOTS) do
        if turtle.getItemCount(slot) > 0 then
            turtle.select(slot)
            if not keptFuel and turtle.refuel(0) then
                keptFuel = true
            else
                while turtle.getItemCount(slot) > 0 do
                    if not turtle.dropUp() then
                        print("Ender chest is full, waiting...")
                        sleep(5)
                    end
                end
            end
        end
    end
    turtle.select(CHEST_SLOT)
    turtle.digUp()
    turtle.select(SLOTS[1])
    return true
end

local function checkInventory()
    if freeSlots() < 2 then unload() end
end

local function forward()
    ensureFuel()
    for _ = 1, 30 do
        clearFront()
        if turtle.forward() then return true end
        turtle.attack()
        sleep(0.2)
    end
    error("Path blocked, stopping.")
end

local function mineStep()
    forward()
    clearUp()
    clearDown()
    checkInventory()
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

if turtle.getItemCount(CHEST_SLOT) == 0 then
    print(("Warning: no ender chest in slot %d."):format(CHEST_SLOT))
end

ensureFuel()
clearUp()
clearDown()

for b = 1, branches do
    for _ = 1, spacing do mineStep() end
    branch()
    print(("Branch %d/%d done, fuel: %s"):format(b, branches, tostring(turtle.getFuelLevel())))
end

turnAround()
for _ = 1, branches * spacing do forward() end
turnAround()
unload()
print("Done.")
