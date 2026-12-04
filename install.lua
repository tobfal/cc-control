local REPO = "https://raw.githubusercontent.com/tobfal/cc-stripminer/main/"

local function download(path)
    local response = http.get(REPO .. path)
    if not response then error("Download failed: " .. path) end
    local body = response.readAll() or ""
    response.close()
    local file = fs.open("/" .. path, "w")
    file.write((body:gsub("\r\n", "\n")))
    file.close()
    print("Installed " .. path)
end

download("config.lua")
local config = dofile("/config.lua")

for _, path in ipairs(config.files) do
    if path ~= "config.lua" then download(path) end
end

print("Done, rebooting...")
sleep(1)
os.reboot()
