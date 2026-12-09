local path = "/startup.lua"
local old = ""
if fs.exists(path) then
    local file = fs.open(path, "r")
    old = file.readAll() or ""
    file.close()
end
if old == "" or old:find("reactor") then
    local file = fs.open(path, "w")
    file.write('shell.run("/fission")\n')
    file.close()
end
shell.run("/fission", ...)
