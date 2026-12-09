local log = {}

local PATH = "/miner.log"
local MAX_SIZE = 96 * 1024

local okConfig, config = pcall(dofile, "/config.lua")

local function timestamp()
    if okConfig and type(config) == "table" and type(config.date) == "function" then
        local ok, value = pcall(config.date, "%H:%M:%S")
        if ok and value then return value end
    end
    if os.date then
        local ok, value = pcall(os.date, "%H:%M:%S")
        if ok and value then return value end
    end
    return tostring(os.clock())
end

function log.write(format, ...)
    local ok, text = pcall(string.format, format, ...)
    if not ok then text = tostring(format) end
    if fs.exists(PATH) and fs.getSize(PATH) > MAX_SIZE then
        if fs.exists(PATH .. ".old") then fs.delete(PATH .. ".old") end
        fs.move(PATH, PATH .. ".old")
    end
    local file = fs.open(PATH, "a")
    if not file then return end
    file.writeLine("[" .. timestamp() .. "] " .. text)
    file.close()
end

function log.upload()
    if not http then return false, "http is disabled" end
    local out = fs.open("/upload.log", "w")
    if not out then return false, "cannot write /upload.log" end
    local any = false
    for _, path in ipairs({ PATH .. ".old", PATH, "/diag.log" }) do
        if fs.exists(path) then
            local file = fs.open(path, "r")
            if file then
                out.writeLine("===== " .. path .. " =====")
                out.write(file.readAll())
                file.close()
                any = true
            end
        end
    end
    out.close()
    if not any then return false, "no log yet" end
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
    return true, code
end

function log.diag(status)
    local config = dofile("/config.lua")
    if type(config.diagText) ~= "function" then return nil end
    return config.diagText("turtle", {
        { "status", function() return config.serialize(status) end },
        { "settings", function()
            local values, keys, lines = config.values(), {}, {}
            for key in pairs(values) do keys[#keys + 1] = key end
            table.sort(keys)
            for _, key in ipairs(keys) do lines[#lines + 1] = key .. " = " .. config.serialize(values[key]) end
            return lines
        end },
        { "inventory", function()
            local lines = { "selected slot " .. turtle.getSelectedSlot() }
            for slot = 1, 16 do
                local item = turtle.getItemDetail(slot)
                if item then lines[#lines + 1] = ("%2d %s x%d"):format(slot, item.name, item.count) end
            end
            return lines
        end },
        { "saved run", function()
            local nav = dofile("/nav.lua")
            return config.serialize(nav.saved())
        end },
        { "ores seen in scans", function() return config.serialize(config.loadSeenOres()) end },
        { "miner.log (end)", config.fileTail(PATH, 8000) },
    })
end

return log
