local config = {}

config.defaults = {
    branches = 10,
    length = 8,
    spacing = 3,
    minFuel = 200,
    refuelTarget = 1000,
    chestSlot = 16,
    modemSlot = 15,
    pickaxeSide = "right",
    commInterval = 8,
    listenTime = 1,
}

config.chestItem = "enderstorage:ender_chest"
config.protocol = "stripminer"

config.preferredFuel = {
    ["minecraft:coal"] = true,
    ["minecraft:charcoal"] = true,
    ["minecraft:coal_block"] = true,
}

config.repo = "https://raw.githubusercontent.com/tobfal/cc-stripminer/main/"

config.files = {
    "startup.lua",
    "config.lua",
    "update.lua",
    "menu.lua",
    "strip.lua",
    "comms.lua",
    "slots.lua",
}

local PREFIX = "strip."

function config.get(key)
    return settings.get(PREFIX .. key, config.defaults[key])
end

function config.set(key, value)
    settings.set(PREFIX .. key, value)
    settings.save()
end

function config.reset()
    for key in pairs(config.defaults) do
        settings.unset(PREFIX .. key)
    end
    settings.save()
end

return config
