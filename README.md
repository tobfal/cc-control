# cc-stripminer

Strip mining program for ComputerCraft mining turtles with an arrow-key menu, automatic refueling, EnderStorage ender chest unloading and auto-update from this repository.

## Install

Put an EnderStorage ender chest, optionally a wireless or ender modem, and some fuel anywhere in the turtle's inventory. The turtle moves the chest to slot 16 and the modem to slot 15 by itself. Then run:

```
wget run https://raw.githubusercontent.com/tobfal/cc-stripminer/main/install.lua
```

The turtle downloads all files, reboots and opens the menu. "Check items" in the menu shows whether pickaxe, chunk controller, ender chest, modem and enough fuel are present. Starting without a pickaxe is blocked, other missing items only give a warning. On every boot it checks this repository for updates.

## Files

- `startup.lua` checks for updates and opens the menu
- `menu.lua` arrow-key menu and settings
- `strip.lua` the strip miner (`strip [branches] [length]` or `strip unload`)
- `update.lua` downloads changed files from this repository
- `comms.lua` remote status and commands over rednet
- `slots.lua` moves the ender chest and modem into their slots
- `config.lua` defaults and file list
- `install.lua` first-time installer

## Remote control

If the turtle has a wireless modem, the turtle swaps its pickaxe for the modem every few steps (setting "Check-in every") and after each branch. The chunk controller stays equipped. During a check-in it broadcasts its status and listens for commands for `listenTime` seconds, then equips the pickaxe again. Commands sent outside a check-in are missed, so a remote should resend until it gets an ack.

All messages use the rednet protocol `stripminer`.

Status (broadcast by the turtle):

```lua
{ type = "status", id = 7, label = "Miner1", phase = "mining", branch = 3, branches = 10,
  position = 9, fuel = 812, freeSlots = 11, chest = true }
```

`phase` is `mining`, `paused`, `returning` or `done`.

Command (sent to the turtle):

```lua
{ type = "command", command = "home", target = 7 }
```

`target` is the turtle's computer ID or label; leave it out to address all turtles. The turtle answers every command addressed to it with `{ type = "ack", id = 7, command = "home", ok = true }`.

| Command | Effect |
| --- | --- |
| `status` | Sends the current status to the sender |
| `pause` | Stays at its position with the modem equipped and keeps broadcasting status every 10 seconds |
| `resume` | Continues mining after `pause` |
| `home` | Stops mining, returns to the start and unloads |
| `unload` | Unloads into the ender chest right away |
