# cc-stripminer

Strip mining program for ComputerCraft mining turtles with an arrow-key menu, automatic refueling, EnderStorage ender chest unloading and auto-update from this repository.

## Install

Put an EnderStorage ender chest in slot 16 and some fuel in the turtle, then run:

```
wget run https://raw.githubusercontent.com/tobfal/cc-stripminer/main/install.lua
```

The turtle downloads all files, reboots and opens the menu. On every boot it checks this repository for updates.

## Files

- `startup.lua` checks for updates and opens the menu
- `menu.lua` arrow-key menu and settings
- `strip.lua` the strip miner (`strip [branches] [length]` or `strip unload`)
- `update.lua` downloads changed files from this repository
- `config.lua` defaults and file list
- `install.lua` first-time installer
