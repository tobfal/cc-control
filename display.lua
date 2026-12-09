local VIEWS = {
    { key = "turtles", file = "/dashboard.lua", label = "Turtles", hint = "mining turtles, ores, fuel" },
    { key = "fission", file = "/reactordisplay.lua", label = "Fission", hint = "fission reactor, boiler, turbine" },
    { key = "me", file = "/medisplay.lua", label = "ME", hint = "ME storage, energy, turtle chest" },
}
local CHOOSE_SECONDS = 60
local args = { ... }
if args[1] == "reactor" then args[1] = "fission" end
if settings.get("display.view") == "reactor" then
    settings.set("display.view", "fission")
    settings.save()
end

local function viewOf(key)
    for _, view in ipairs(VIEWS) do
        if view.key == key then return view end
    end
    return nil
end

if args[1] and viewOf(args[1]) then
    settings.set("display.view", args[1])
    settings.save()
end

local function selfUpdate(force)
    local ok, config = pcall(dofile, "/config.lua")
    if not ok or type(config) ~= "table" or type(config.selfUpdate) ~= "function" then return nil, "config.lua missing or outdated" end
    return config.selfUpdate("display", force)
end

if selfUpdate(false) then os.reboot() end

local function current()
    return viewOf(settings.get("display.view")) or VIEWS[1]
end

local function choose()
    local monitor = peripheral.find("monitor")
    if not monitor then return end
    monitor.setTextScale(1)
    local w, h = monitor.getSize()
    local selected = current()
    local boxes = {}
    local function draw()
        monitor.setBackgroundColor(colors.black)
        monitor.clear()
        monitor.setCursorPos(2, 1)
        monitor.setTextColor(colors.white)
        monitor.write("Show on this display:")
        local boxH = math.max(1, math.floor((h - 3) / #VIEWS) - 1)
        local y = 3
        for i, view in ipairs(VIEWS) do
            local active = view == selected
            monitor.setBackgroundColor(active and colors.blue or colors.gray)
            monitor.setTextColor(colors.white)
            for row = 0, boxH - 1 do
                monitor.setCursorPos(2, y + row)
                monitor.write(string.rep(" ", w - 2))
            end
            monitor.setCursorPos(4, y + math.floor((boxH - 1) / 2))
            local label = view.label .. (active and "  (now)" or "")
            if w - 4 > #label + 3 + #view.hint then label = label .. "  " .. view.hint end
            monitor.write(label:sub(1, w - 4))
            boxes[i] = { y1 = y, y2 = y + boxH - 1, view = view }
            y = y + boxH + 1
        end
        monitor.setBackgroundColor(colors.black)
    end
    draw()
    term.clear()
    term.setCursorPos(1, 1)
    print("Choose the view on the monitor or press 1 2 3.")
    local timer = os.startTimer(CHOOSE_SECONDS)
    while true do
        local event, a, b, c = os.pullEvent()
        if event == "monitor_touch" then
            for _, box in ipairs(boxes) do
                if c >= box.y1 and c <= box.y2 then
                    settings.set("display.view", box.view.key)
                    settings.save()
                    return
                end
            end
        elseif event == "char" and tonumber(a) and VIEWS[tonumber(a)] then
            settings.set("display.view", VIEWS[tonumber(a)].key)
            settings.save()
            return
        elseif event == "timer" and a == timer then
            return
        end
    end
end

while true do
    local view = current()
    local host = { view = view.key }
    local ok = os.run({ displayHost = host, shell = shell, multishell = multishell }, view.file, "hosted")
    if not ok then
        print("The " .. view.label .. " view stopped with an error, restarting in 10 seconds.")
        sleep(10)
        os.reboot()
    end
    if host.result == "choose" then
        choose()
    elseif host.result ~= "switch" then
        return
    end
end
