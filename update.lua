local changed = {}

if not http then
    print("HTTP API is disabled.")
    return changed
end

if not fs.exists("/config.lua") then
    print("config.lua not found.")
    return changed
end

local config = dofile("/config.lua")

local function fetch(path)
    local response = http.get(config.repo .. path)
    if not response then return nil end
    local body = response.readAll() or ""
    response.close()
    return (body:gsub("\r\n", "\n"))
end

local function readFile(path)
    if not fs.exists(path) then return nil end
    local file = fs.open(path, "r")
    local content = file.readAll()
    file.close()
    return content
end

local checked = {}

local function updateFiles(files)
    for _, path in ipairs(files) do
        if not checked[path] then
            checked[path] = true
            local remote = fetch(path)
            if not remote then
                print("Download failed: " .. path)
            elseif not load(remote, path) then
                print("Invalid Lua, skipped: " .. path)
            elseif remote ~= readFile("/" .. path) then
                local file = fs.open("/" .. path, "w")
                file.write(remote)
                file.close()
                changed[#changed + 1] = path
                print("Updated " .. path)
            end
        end
    end
end

updateFiles(config.files)

for _, path in ipairs(changed) do
    if path == "config.lua" then
        updateFiles(dofile("/config.lua").files)
        break
    end
end

if #changed == 0 then print("Everything up to date.") end

return changed
