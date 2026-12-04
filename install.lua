local REPO = "https://raw.githubusercontent.com/tobfal/cc-stripminer/main/"

local function download(path)
    local stamp = os.epoch and os.epoch("utc") or math.random(1, 1000000000)
    local response = http.get(REPO .. path .. "?t=" .. stamp)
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

if args[1] == "remote" then
    download("remote.lua")
    local file = fs.open("/startup.lua", "w")
    file.write('shell.run("/remote")\n')
    file.close()
    print("Remote installed.")
else
    for _, path in ipairs(config.files) do
        if path ~= "config.lua" then download(path) end
    end
end

print("Done, rebooting...")
sleep(1)
os.reboot()
