local API = "https://api.github.com/repos/tobfal/cc-control/commits/main"
local RAW = "https://raw.githubusercontent.com/tobfal/cc-control/"

local function resolveBase(fallback)
    local response = http.get(API, { ["Accept"] = "application/vnd.github.sha", ["User-Agent"] = "cc-control" })
    if response then
        local sha = (response.readAll() or ""):match("^%x+")
        response.close()
        if sha and #sha >= 7 then return RAW .. sha .. "/", sha end
    end
    return fallback, nil
end

local REPO, sha = resolveBase(RAW .. "main/")
if sha then print("Installing commit " .. sha:sub(1, 7)) end

local function download(path)
    local stamp = os.epoch and os.epoch("utc") or math.random(1, 1000000000)
    local response = http.get(REPO .. path .. (sha and "" or "?t=" .. stamp))
    if not response then error("Download failed: " .. path) end
    local body = response.readAll() or ""
    response.close()
    local file = fs.open("/" .. path, "w")
    file.write((body:gsub("\r\n", "\n")))
    file.close()
    print("Installed " .. path)
end

local args = { ... }

download("config.lua")
local config = dofile("/config.lua")

local programs = { remote = true, dashboard = true, reactor = true, reactordisplay = true }

if programs[args[1]] then
    download(args[1] .. ".lua")
    local file = fs.open("/startup.lua", "w")
    file.write('shell.run("/' .. args[1] .. '")\n')
    file.close()
    print(args[1] .. " installed.")
else
    for _, path in ipairs(config.files) do
        if path ~= "config.lua" then download(path) end
    end
end

print("Done, rebooting...")
sleep(1)
os.reboot()
