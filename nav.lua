local nav = {}

local STATE_FILE = "/.miner_state"
local TEMP_FILE = STATE_FILE .. ".tmp"
local VISITED_LIMIT = 64

local DX = { [0] = 0, [1] = 1, [2] = 0, [3] = -1 }
local DZ = { [0] = 1, [1] = 0, [2] = -1, [3] = 0 }

local state

local function key(x, y, z)
    return x .. "," .. y .. "," .. z
end

local function fresh(job)
    return { x = 0, y = 0, z = 0, facing = 0, vein = {}, visited = { key(0, 0, 0) }, job = job }
end

local function save()
    local file = fs.open(TEMP_FILE, "w")
    file.write(textutils.serialize(state))
    file.close()
    if fs.exists(STATE_FILE) then fs.delete(STATE_FILE) end
    fs.move(TEMP_FILE, STATE_FILE)
end

local function parse(path)
    if not fs.exists(path) then return nil end
    local file = fs.open(path, "r")
    local content = file.readAll()
    file.close()
    local data = textutils.unserialize(content or "")
    if type(data) ~= "table" or type(data.job) ~= "table" then return nil end
    return data
end

local function visit()
    local k = key(state.x, state.y, state.z)
    local visited = state.visited
    if visited[#visited] ~= k then
        visited[#visited + 1] = k
        if #visited > VISITED_LIMIT then table.remove(visited, 1) end
    end
end

local function apply(kind, facing, record)
    if kind == "f" then
        state.x = state.x + DX[facing]
        state.z = state.z + DZ[facing]
    elseif kind == "u" then
        state.y = state.y + 1
    elseif kind == "d" then
        state.y = state.y - 1
    end
    if record == "push" then
        state.vein[#state.vein + 1] = { kind = kind, facing = facing }
    elseif record == "pop" then
        state.vein[#state.vein] = nil
    end
    visit()
end

function nav.saved()
    return parse(TEMP_FILE) or parse(STATE_FILE)
end

function nav.load()
    state = nav.saved()
    if not state then return false, "No saved run." end
    state.visited = state.visited or {}

    local pending = state.pending
    if pending then
        local fuel = turtle.getFuelLevel()
        if type(fuel) ~= "number" or type(pending.fuel) ~= "number" then
            return false, "A move was interrupted and fuel is unlimited, so the position is unknown."
        end
        if fuel == pending.fuel - 1 then apply(pending.kind, pending.facing, pending.record) end
        state.pending = nil
    end

    if state.pendingTurn then
        local delta = state.pendingTurn
        local candidates, seen = {}, {}
        for _, facing in ipairs(state.candidates or { state.facing }) do
            for _, option in ipairs({ (facing + delta) % 4, facing }) do
                if not seen[option] then
                    seen[option] = true
                    candidates[#candidates + 1] = option
                end
            end
        end
        state.candidates = candidates
        state.facing = candidates[1]
        state.pendingTurn = nil
    end

    if state.candidates and #state.candidates <= 1 then state.candidates = nil end
    save()
    return true
end

function nav.start(job)
    state = fresh(job)
    save()
end

function nav.clear()
    state = nil
    if fs.exists(STATE_FILE) then fs.delete(STATE_FILE) end
    if fs.exists(TEMP_FILE) then fs.delete(TEMP_FILE) end
end

function nav.active() return state ~= nil end
function nav.save() if state then save() end end
function nav.job() return state.job end
function nav.x() return state.x end
function nav.y() return state.y end
function nav.z() return state.z end
function nav.facing() return state.facing end
function nav.veinDepth() return #state.vein end
function nav.lastVein() return state.vein[#state.vein] end
function nav.ambiguous() return state.candidates ~= nil end

function nav.visitedCells()
    local cells = {}
    for _, k in ipairs(state.visited) do
        local x, y, z = k:match("^(-?%d+),(-?%d+),(-?%d+)$")
        if x then cells[#cells + 1] = { x = tonumber(x), y = tonumber(y), z = tonumber(z) } end
    end
    return cells
end

local function isVisited(x, y, z)
    local k = key(x, y, z)
    for _, v in ipairs(state.visited) do
        if v == k then return true end
    end
    return false
end

function nav.isVisited(x, y, z)
    return isVisited(x, y, z)
end

function nav.observeFront(solid)
    if not state.candidates or not solid then return true end
    local keep = {}
    for _, facing in ipairs(state.candidates) do
        if not isVisited(state.x + DX[facing], state.y, state.z + DZ[facing]) then
            keep[#keep + 1] = facing
        end
    end
    if #keep == 0 then return false end
    state.facing = keep[1]
    state.candidates = #keep > 1 and keep or nil
    save()
    return true
end

function nav.filterFacing(keepFn)
    if not state.candidates then return true end
    local keep = {}
    for _, facing in ipairs(state.candidates) do
        if keepFn(facing, state.facing) then keep[#keep + 1] = facing end
    end
    if #keep == 0 then return false end
    state.facing = keep[1]
    state.candidates = #keep > 1 and keep or nil
    save()
    return true
end

local function move(kind, fn, record)
    local facing = state.facing
    state.pending = { kind = kind, facing = facing, record = record, fuel = turtle.getFuelLevel() }
    save()
    local ok, reason = fn()
    if ok then apply(kind, facing, record) end
    state.pending = nil
    save()
    return ok, reason
end

function nav.forward(record) return move("f", turtle.forward, record) end
function nav.up(record) return move("u", turtle.up, record) end
function nav.down(record) return move("d", turtle.down, record) end

local function turn(delta, fn)
    state.pendingTurn = delta
    save()
    fn()
    state.facing = (state.facing + delta) % 4
    if state.candidates then
        for i, facing in ipairs(state.candidates) do
            state.candidates[i] = (facing + delta) % 4
        end
    end
    state.pendingTurn = nil
    save()
end

function nav.turnLeft() turn(3, turtle.turnLeft) end
function nav.turnRight() turn(1, turtle.turnRight) end

function nav.face(target)
    local diff = (target - state.facing) % 4
    if diff == 1 then
        nav.turnRight()
    elseif diff == 2 then
        nav.turnRight()
        nav.turnRight()
    elseif diff == 3 then
        nav.turnLeft()
    end
end

return nav
