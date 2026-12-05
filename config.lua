local config = {}

config.version = "1.6.4"

config.defaults = {
    branches = 10,
    length = 8,
    spacing = 3,
    minFuel = 500,
    refuelTarget = 10000,
    chestSlot = 16,
    modemSlot = 15,
    pickaxeSide = "right",
    commInterval = 8,
    listenTime = 1,
    dropTrash = true,
    veinMine = true,
    veinLimit = 32,
    geoScan = true,
    scannerSlot = 14,
    scanRadius = 8,
    scanInterval = 16,
    scanBudget = 512,
    geoLength = 256,
    pattern = "line",
    remoteIdle = true,
    yRange = 8,
    fuelFromChest = true,
}

config.chestItem = "enderstorage:ender_chest"
config.scannerItem = "advancedperipherals:geo_scanner"
config.protocol = "stripminer"

config.trash = {
    ["minecraft:cobblestone"] = true,
    ["minecraft:cobbled_deepslate"] = true,
    ["minecraft:stone"] = true,
    ["minecraft:deepslate"] = true,
    ["minecraft:dirt"] = true,
    ["minecraft:gravel"] = true,
    ["minecraft:tuff"] = true,
    ["minecraft:andesite"] = true,
    ["minecraft:diorite"] = true,
    ["minecraft:granite"] = true,
    ["minecraft:calcite"] = true,
    ["minecraft:netherrack"] = true,
}

config.extraOres = {
    ["minecraft:ancient_debris"] = true,
}

config.fuelItems = {
    ["minecraft:coal"] = true,
    ["minecraft:charcoal"] = true,
    ["minecraft:coal_block"] = true,
    ["minecraft:blaze_rod"] = true,
    ["minecraft:dried_kelp_block"] = true,
    ["minecraft:lava_bucket"] = true,
}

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
    "nav.lua",
    "tools.lua",
    "log.lua",
    "diag.lua",
    "idle.lua",
    "pos.lua",
}

config.remoteFiles = {
    "config.lua",
    "remote.lua",
}

local PREFIX = "strip."

function config.protocolName()
    local group = settings.get(PREFIX .. "group")
    if type(group) == "string" and group ~= "" then return config.protocol .. ":" .. group end
    return config.protocol
end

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
