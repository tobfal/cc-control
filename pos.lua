local config = dofile("/config.lua")

local pos = {}

local DIRS = { [0] = { 0, -1 }, [1] = { 1, 0 }, [2] = { 0, 1 }, [3] = { -1, 0 } }
local NAMES = { [0] = "north", [1] = "east", [2] = "south", [3] = "west" }

function pos.get()
    local value = config.get("worldPos")
    if type(value) ~= "table" then return nil end
    return { x = value.x, y = value.y, z = value.z, facing = value.facing }
end

function pos.set(value)
    if value then
        config.set("worldPos", { x = value.x, y = value.y, z = value.z, facing = value.facing })
    else
        config.set("worldPos", nil)
    end
end

function pos.facingName(facing)
    return NAMES[facing] or "?"
end

function pos.parseFacing(text)
    if type(text) == "number" then return text % 4 end
    if type(text) ~= "string" then return nil end
    local first = text:lower():sub(1, 1)
    for index, name in pairs(NAMES) do
        if name:sub(1, 1) == first then return index end
    end
    return nil
end

function pos.text(value)
    value = value or pos.get()
    if not value then return "unknown" end
    return ("%d %d %d %s"):format(value.x, value.y, value.z, pos.facingName(value.facing))
end

function pos.step(kind)
    local value = pos.get()
    if not value then return end
    local dir = DIRS[value.facing]
    if kind == "forward" then
        value.x, value.z = value.x + dir[1], value.z + dir[2]
    elseif kind == "back" then
        value.x, value.z = value.x - dir[1], value.z - dir[2]
    elseif kind == "up" then
        value.y = value.y + 1
    elseif kind == "down" then
        value.y = value.y - 1
    elseif kind == "left" then
        value.facing = (value.facing + 3) % 4
    elseif kind == "right" then
        value.facing = (value.facing + 1) % 4
    end
    pos.set(value)
end

function pos.fromNav(start, x, y, z, facing)
    if not start then return nil end
    local forward, right = DIRS[start.facing], DIRS[(start.facing + 1) % 4]
    return {
        x = start.x + x * right[1] + z * forward[1],
        y = start.y + y,
        z = start.z + x * right[2] + z * forward[2],
        facing = (start.facing + facing) % 4,
    }
end

return pos
