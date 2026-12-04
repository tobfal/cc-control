local log = {}

local PATH = "/miner.log"
local MAX_SIZE = 96 * 1024

local function timestamp()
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

return log
