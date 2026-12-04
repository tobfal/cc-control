local config = dofile("/config.lua")
local tools = dofile("/tools.lua")
local slots = dofile("/slots.lua")

local PATH = "/diag.log"
local lines = {}

local function add(format, ...)
    local ok, text = pcall(string.format, format, ...)
    lines[#lines + 1] = ok and text or tostring(format)
end

local function dump(value, depth)
    depth = depth or 0
    if type(value) ~= "table" then return tostring(value) end
    if depth > 3 then return "{...}" end
    local parts = {}
    local count = 0
    for k, v in pairs(value) do
        count = count + 1
        if count > 40 then
            parts[#parts + 1] = "..."
            break
        end
        parts[#parts + 1] = tostring(k) .. "=" .. dump(v, depth + 1)
    end
    return "{" .. table.concat(parts, ", ") .. "}"
end

local function analyse(name, ok, result, err)
    if not ok then
        add("%s: error %s", name, tostring(result))
        return
    end
    if type(result) ~= "table" then
        add("%s: returned %s, %s", name, tostring(result), tostring(err))
        return
    end
    add("%s: %d entries", name, #result)
    local maxX, maxY, maxZ, airCount, oreCount = 0, 0, 0, 0, 0
    local fields = {}
    for _, block in ipairs(result) do
        for k in pairs(block) do fields[k] = true end
        if type(block.x) == "number" then
            maxX = math.max(maxX, math.abs(block.x))
            maxY = math.max(maxY, math.abs(block.y))
            maxZ = math.max(maxZ, math.abs(block.z))
        end
        if type(block.name) == "string" and block.name:find("air") then airCount = airCount + 1 end
        if type(block.name) == "string" and block.name:find("_ore") then oreCount = oreCount + 1 end
    end
    local names = {}
    for k in pairs(fields) do names[#names + 1] = k end
    table.sort(names)
    add("  fields: %s", table.concat(names, ", "))
    add("  max |x| %d, |y| %d, |z| %d", maxX, maxY, maxZ)
    add("  air entries %d, ore entries %d", airCount, oreCount)
    for i = 1, math.min(3, #result) do
        add("  sample %d: %s", i, dump(result[i]))
    end
    for _, block in ipairs(result) do
        if type(block.name) == "string" and block.name:find("_ore") then
            add("  ore sample: %s", dump(block))
            break
        end
    end
    local origin
    for _, block in ipairs(result) do
        if block.x == 0 and block.y == 0 and block.z == 0 then origin = block end
    end
    add("  entry at 0,0,0: %s", origin and dump(origin) or "none")
end

add("cc-stripminer diagnostics, version %s", tostring(config.version))
add("host: %s", tostring(_HOST))
add("label: %s, id: %s", tostring(os.getComputerLabel()), tostring(os.getComputerID()))
add("fuel: %s / %s", tostring(turtle.getFuelLevel()), tostring(turtle.getFuelLimit()))
add("getEquippedLeft available: %s", tostring(turtle.getEquippedLeft ~= nil))
if turtle.getEquippedLeft then
    add("equipped left: %s", dump(turtle.getEquippedLeft()))
    add("equipped right: %s", dump(turtle.getEquippedRight()))
end
for _, side in ipairs({ "left", "right" }) do
    add("peripheral %s: %s", side, dump({ peripheral.getType(side) }))
end
for slot = 1, 16 do
    local item = turtle.getItemDetail(slot)
    if item then add("slot %d: %s x%d", slot, item.name, item.count) end
end
local ok, data = turtle.inspect()
add("inspect front: %s %s", tostring(ok), dump(data))
ok, data = turtle.inspectDown()
add("inspect down: %s %s", tostring(ok), dump(data))

tools.restore()
slots.arrange()
local scannerSlot = config.get("scannerSlot")
if not slots.isScanner(turtle.getItemDetail(scannerSlot)) then
    add("no geo scanner in slot %d", scannerSlot)
else
    local side = tools.pickaxeSide()
    add("pickaxe side: %s", side)
    if not tools.swap(side, scannerSlot) then
        add("could not equip the scanner")
    else
        add("after swap, peripheral %s: %s", side, dump({ peripheral.getType(side) }))
        local scanner = peripheral.wrap(side)
        if not scanner then
            add("peripheral.wrap returned nil")
        else
            local methods = peripheral.getMethods(side) or {}
            table.sort(methods)
            add("methods: %s", table.concat(methods, ", "))
            for _, name in ipairs({ "getFuelLevel", "getMaxFuelLevel", "getScanCooldown", "getOperationCooldown" }) do
                if scanner[name] then add("%s(): %s", name, dump({ pcall(scanner[name]) })) end
            end
            if scanner.cost then add("cost(8): %s", dump({ pcall(scanner.cost, 8) })) end
            if scanner.getConfiguration then add("getConfiguration(): %s", dump({ pcall(scanner.getConfiguration) })) end
            local fuelBefore = turtle.getFuelLevel()
            for _, name in ipairs({ "scan", "scanBlocks" }) do
                if scanner[name] then
                    local called, result, err = pcall(scanner[name], 8)
                    analyse(name .. "(8)", called, result, err)
                    add("  fuel after %s: %s (before %s)", name, tostring(turtle.getFuelLevel()), tostring(fuelBefore))
                    fuelBefore = turtle.getFuelLevel()
                    sleep(3)
                else
                    add("%s: not available", name)
                end
            end
            if scanner.chunkAnalyze then
                add("chunkAnalyze(): %s", dump({ pcall(scanner.chunkAnalyze) }))
            end
        end
        if not tools.swap(side, scannerSlot) then add("could not re-equip the pickaxe") end
    end
end

local file = fs.open(PATH, "w")
for _, line in ipairs(lines) do file.writeLine(line) end
file.close()
print(("Wrote %s (%d lines)."):format(PATH, #lines))
print(("Computer ID %d, file is in"):format(os.getComputerID()))
print(("saves/<world>/computercraft/computer/%d/"):format(os.getComputerID()))
