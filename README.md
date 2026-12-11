# cc-control

Current version: see `config.version` in `config.lua`. The menu shows it in the bottom right corner, and "Check for updates" reports the old and new version.

ComputerCraft programs for an ATM10 base, all updating themselves from this repository:

- **Strip miner** for mining turtles with an arrow-key menu, automatic refueling, EnderStorage ender chest unloading and a dashboard.
- **Reactor control** for a Mekanism fission reactor with boiler and turbine: automatic SCRAM, auto restart and burn rate control.
- **ME bridge** backend for an Applied Energistics network: storage and energy overview, watched items with rates, automatic stock keeping through autocrafting.
- **Remote** for a pocket computer that lists and controls turtles, reactors and ME bridges.
- **Display** for big advanced monitors that shows the turtles, a reactor or an ME bridge, switchable at the monitor.
- **Web gateway** that forwards commands from the internet (through ntfy.sh) to every device and sends answers and alarms back.

This repository was called `cc-stripminer` before. Devices installed from the old name keep updating, GitHub forwards the old address.

## Strip miner

### Install

Put an EnderStorage ender chest, optionally a wireless or ender modem and an Advanced Peripherals geo scanner, and some fuel anywhere in the turtle's inventory. The turtle moves the chest to slot 16, the modem to slot 15 and the geo scanner to slot 14 by itself. Then run:

```
wget run https://raw.githubusercontent.com/tobfal/cc-control/main/install.lua
```

The turtle downloads all files, reboots and opens the menu. "Check items" in the menu shows whether pickaxe, chunk controller, ender chest, modem and enough fuel are present. Starting without a pickaxe is blocked, other missing items only give a warning. On every boot it checks this repository for updates.

### Files

- `startup.lua` checks for updates and opens the menu
- `menu.lua` arrow-key menu and settings
- `strip.lua` the strip miner (`strip [branches] [length]` or `strip unload`)
- `update.lua` downloads changed files from this repository (see "Updates")
- `comms.lua` remote status and commands over rednet
- `slots.lua` moves the ender chest, modem and geo scanner into their slots and checks equipment
- `tools.lua` swaps the pickaxe for the modem or geo scanner and back
- `nav.lua` tracks position and facing and saves them for resuming
- `config.lua` defaults and file list
- `install.lua` first-time installer
- `log.lua` writes events to `/miner.log` (rotated to `/miner.log.old`)
- `idle.lua` answers remote commands while the turtle is idle in its menu
- `pos.lua` keeps track of the turtle's world position and facing
- `remote.lua` the remote control for a pocket computer or computer (not installed on turtles)
- `fission.lua` the fission reactor controller and `fusion.lua` the fusion reactor controller (not installed on turtles)
- `display.lua` with `dashboard.lua`, `reactordisplay.lua` and `medisplay.lua` the monitor display and its three views (not installed on turtles)
- `diag.lua` tests the geo scanner and equipment and writes `/diag.log` ("Diagnostics" in the menu)

### Name

"Name" in the menu sets the turtle's computer label. It is shown in the title bar, sent in every status message and can be used as `target` in commands. A labelled turtle also keeps its programs and saved run when it is broken and placed again.

### Mining behaviour

- **Endless mode:** set "Branches" to 0 (shown as "endless") or run `strip 0 <length>`. The turtle keeps adding branches and never reserves fuel for the way home, since it unloads through the ender chest anyway. When it runs out of fuel it waits in the tunnel with phase `waiting`, keeps reporting its position over the modem, and continues as soon as fuel is put into its inventory. The `home` command still brings it back.

- **Trash:** cobblestone, stone, deepslate, dirt, gravel, tuff, andesite, diorite, granite, calcite and netherrack are dropped in the tunnel before unloading, so the ender chest only receives useful items. The list is `config.trash`, and it can be switched off with "Drop trash" in the settings.
- **Ore veins:** at every step the turtle checks the walls left and right at its own height and the blocks it digs above and below. When it finds an ore (`c:ores` or `forge:ores` tag, a name ending in `_ore`, or `config.extraOres`) it follows the whole vein and comes back to the tunnel. `veinLimit` caps the blocks per vein. Switch it off with "Vein mining" in the settings.
- **Geo scanner:** with an Advanced Peripherals geo scanner in the inventory (and "Geo scanner" on in the settings) the turtle stops turning at every step. Every `scanInterval` blocks (default 16) it swaps the scanner in for the pickaxe, scans a radius of `scanRadius` (default 8), digs to every ore in range (nearest first, up to `scanBudget` moves per scan) and goes straight back to where it left the tunnel. It works out how its own directions map to the world by comparing the first scans with the tunnel it has dug. Both peripheral names (`geo_scanner` on 1.21.1+, `geoScanner` before) and both scan functions (`scan`, `scanBlocks`) are supported. If scans keep failing it says why on screen, logs it and falls back to checking the walls. "Scan pattern" in the settings chooses between a single straight 1x1 line (`line`, default, length "Line length", 0 = endless; an endless line turns at the world border: the turtle moves 2 x `scanRadius` + 1 blocks (17 by default) to the right, so its next scans cover fresh rock, and mines a new line back in the opposite direction, always moving further the same way; if the first line has no room to the right it goes left instead, and when the border blocks the way aside later it ends and returns to the start of its current line. Each new line is a new run origin, so `home` and the position in the status refer to the start of the current line) and the normal strip mine with branches (`strip`). With the scanner a wider "Spacing" (for example 16) avoids scanning the same rock twice.
- **Fuel from the ender chest:** put coal, charcoal, coal blocks, blaze rods, dried kelp blocks or lava buckets (`config.fuelItems`, plus anything with "coal" in its name) into the same ender chest. Every time the turtle unloads it tops up to "Refuel to" from there, and when it runs low it places the chest just to fetch fuel (at most once a minute if the chest has none). It reads the chest with `list()` and moves a fuel stack to the first slot with `pushItems` before taking it; if that is not possible it takes the stacks in front, refuels and puts the rest back. Switch it off with "Fuel from chest" in the settings.
- **Height limit:** "Max Y offset" (default 8) is the furthest the turtle goes above or below its start height when it follows ores, with or without the geo scanner. The tunnel itself always stays at the start height.
- **Target ores:** "Target ores" in the settings (on the turtle or the remote) opens a list to pick ores, e.g. only osmium. After a scan the turtle then only travels to those ores, other ores right next to its path are still taken. Nothing picked means all ores. The list shows the ores the turtle has seen in its scans with a count, plus common ores and "other ore..." for any name. Names are matched without mod prefix and variant, so `osmium` covers `mekanism:osmium_ore` and `mekanism:deepslate_osmium_ore`.
- **Resume:** position, facing and progress are saved before and after every move and turn in `/.miner_state`. After a server restart or a chunk reload the turtle finds the saved run on boot and resumes after a 10 second countdown (press any key to go to the menu instead, where "Resume saved run" is available). An interrupted move is recovered from the fuel level. After an interrupted turn the turtle works out its facing by comparing the walls around it with the cells it has already visited, and stops instead of guessing if that is not possible. An ender chest that was placed during the interruption is picked up again, a modem that was equipped is swapped back for the pickaxe, and a vein that was being mined is backed out before mining continues.
- A run stopped by an error or Ctrl+T is not resumed automatically, only through "Resume saved run" in the menu, in case the turtle was moved in the meantime.
- With unlimited fuel an interrupted move cannot be detected, so such a run is not resumed.
- **Fuel:** before every step and every vein block the turtle checks that it has enough fuel to get home and turns back if not.

### Remote control

Install the remote on a pocket computer or computer with a wireless or ender modem:

```
wget run https://raw.githubusercontent.com/tobfal/cc-control/main/install.lua?t=1 remote
```

The start screen shows four groups, Reactors, Storage (ME bridges), Turtles and Displays, each with how many there are, their states (problems first, e.g. "1 chest full, 2 mining") and either the total power produced and used or how many are outdated. Enter or a tap opens the group. The turtle list shows every turtle in range with name, state (chest full, low fuel and no signal included), Y level, fuel and target ores; an asterisk marks turtles with an older version than the remote. Pick one with the arrow keys or by tapping it. The menu only shows actions that fit the turtle's state: when idle start or resume, go to Y, move, set position, settings, refuel, unload, rename; when mining pause or continue, stop here, return home, unload, refuel; always update, upload log and reboot. Commands run in the background: the remote resends them until the turtle confirms, shows the running command under the turtle and pops up the result at the bottom, so you can keep using the remote meanwhile. Turtles with problems (chest full, out of fuel, low fuel, no signal) are listed first. Settings show the current value of every setting. "Mined items" shows what a mining turtle has unloaded in its current run. A opens "All devices" with update outdated and update all (turtles, reactors, ME bridges and displays), pause all and continue all (turtles), upload all logs (turtles, reactors and ME bridges) and reboot all displays. M shows the last 40 results, for example all pastebin codes after uploading logs. The remote updates itself on start; U updates it now, G changes the group, Q quits.

While a turtle is idle in its menu it keeps the modem equipped instead of the pickaxe (the chunk controller stays) and answers right away. While mining it only listens during its check-ins every `commInterval` moves, so the remote resends a command until the turtle confirms it. `stop` leaves the turtle where it is with the run saved, `home` brings it back, `update` stops, updates, reboots and then continues the run on its own. A turtle that is already on its way home finishes the way home (unloading as usual) and updates when it arrives. If unloading frees no space, the turtle counts it as failed and waits 15 seconds before it tries again.

#### Groups

Set the same group on your turtles ("Group" in the settings) and on your remote (asked on first start, G in the list) to keep them apart from other players' turtles, like a shared password. Turtles only answer commands of their group and remotes only list turtles of their own group. The group becomes part of the rednet protocol (`stripminer:<group>`); an empty group uses the public `stripminer` protocol. Rednet is not encrypted, so this keeps friends apart but is not real security.

#### Position

Give the turtle its coordinates and facing once ("Pos" in the menu or "Set position" on the remote, values from F3). From then on it updates them with every move and turn, also while mining, and reports them in its status. "Go to Y" uses them.

#### Protocol

All messages use the rednet protocol `stripminer`. Commands are `{ type = "command", command = "...", target = id or label, seq = number }`; `seq` stops a resent command from running twice. Every command gets `{ type = "ack", command = ..., ok = known }`, idle turtles also send `{ type = "result", command = ..., ok = ..., message = ... }`. Status messages contain `phase` (`idle`, `mining`, `paused`, `waiting`, `chest_full`, `returning`, `done`), `fuel`, `world` (`x`, `y`, `z`, `facing` 0 = north), `version` and more.

| Command | Idle | Mining | Extra fields |
| --- | --- | --- | --- |
| `status` | yes | yes | |
| `start` | yes | | `force` to replace a saved run |
| `stop` | | yes | |
| `home` | yes (saved run) | yes | |
| `resume` | yes (saved run) | yes (after pause) | |
| `pause` | | yes | |
| `unload` | yes | yes | |
| `update` | yes | yes | |
| `refuel` | yes | yes | |
| `ores` | yes | yes | answers with the ores seen in scans and the current targets |
| `config` | yes | yes | answers with all current settings |
| `log` | yes | yes | uploads miner.log, miner.log.old and diag.log to pastebin and answers with the code |
| `diag` | yes | yes | answers with a diagnostics text in `text` (see "Collected diagnostics") |
| `reboot`, `discard` | yes | | |
| `move` | yes | | `dir` (up, down, forward, back, left, right), `count` |
| `setpos` | yes | | `x`, `y`, `z`, `facing` |
| `gotoy` | yes | | `value` |
| `set` | yes | | `key`, `value` |
| `name` | yes | | `value` |

### Dashboard

The turtles view of the [display](#display) is a control center for all mining turtles of its group on an advanced monitor (bigger is better):

```
wget run https://raw.githubusercontent.com/tobfal/cc-control/main/install.lua?t=1 display turtles
```

A summary bar shows how many turtles are in each state plus total ores per minute and ores. Each turtle has a card with its name, state, target ores, position, fuel bar, ores, ores per minute, scans, unloads, moves, version, runtime and last report, plus ores/min and fuel graphs when there is room. The fuel line shows the estimated time until the tank is empty, from the fuel used minus fuel gained over the last 30 minutes ("stable" when the turtle refuels itself faster than it burns). Ores today and in total are added up by the dashboard, so they survive turtle restarts, resumes and updates. The bottom line is an event ticker with the newest events first: state changes (mining, chest full, low fuel, no signal, idle and so on), new turtles, updates and target changes. Problems take over the card header and blink: chest full, out of fuel, low fuel (under 2000), no chest, and no signal for 3 minutes. Tap a card to open the detail view with all values, the items it mined today and in total (counted when unloaded into the ender chest, trash excluded, targets in green), a chart of the ores the turtle has seen in its scans (targets in green, fetched with the read-only `ores` query) graphs for ores per minute (averaged over 5 minutes), fuel and distance, and a bar chart of ores per day for the last 7 days. The dashboard only displays; control the turtles with the remote. History is sampled every 20 seconds while a turtle mines, kept for 3 hours and saved to /dashboard.dat every minute. Graphs use the 2x3 pixel characters of CC. The dashboard updates itself on start and every 30 minutes. Keys on the computer: Q quits, U updates now, G changes the group.

## Fission control

A computer next to the reactor watches and controls a Mekanism fission reactor, its thermoelectric boiler and industrial turbine. Put a wired modem on the reactor (Logic Adapter or a port), on a boiler valve and on a turbine valve, connect them to the computer with networking cable and right-click every modem once so it turns red. `peripherals` should then list `fissionReactorLogicAdapter_0`, `boilerValve_0` and `turbineValve_0`. Add a wireless or ender modem so the remote and the display can reach it. Then run:

```
wget run https://raw.githubusercontent.com/tobfal/cc-control/main/install.lua?t=1 fission
```

It asks for the group on first start (the same group as your remote and display).

### Safety

About five times a second the computer reads all values (in parallel, the time it takes is shown as "read" on its screen) and checks the reactor and SCRAMs it as soon as one of these limits is hit. All limits can be changed on the computer (L) or with the remote ("Safety limits").

| Limit | Default | Restarts when |
| --- | --- | --- |
| Reactor not found or not formed | | only manually if it was lost while running, otherwise when it is back |
| Damage above "Max damage" | 0% | only manually |
| Temperature above "Max temperature" | 1000 K | 200 K below the limit |
| Reactor coolant below "Min reactor coolant" | 20% | 20 points above the limit |
| Hot coolant in the reactor above "Max hot coolant" | 80% | 30 points below the limit |
| Boiler missing | | when it is back |
| Boiler water below "Min boiler water" | 20% | 20 points above the limit |
| Boiler steam above "Max boiler steam" | 90% | 30 points below the limit |
| Turbine missing | | when it is back |
| Turbine energy at "Stop at turbine energy" | 95% | at "Resume at turbine energy" (70%) |
| Waste at "Max waste" | 90% | 30 points below the limit |

Boiler and turbine limits only apply once the computer has seen a boiler or turbine, so a water cooled reactor without boiler works too. Reactor, boiler or turbine only count as missing after one second without an answer, so a single failed read does not cause a SCRAM; the other limits act on the first reading.

With "Auto restart" on (default) the reactor starts again "Restart delay" seconds (default 10) after every limit is fine again. Damage, a reactor that disappears while the program watches it and three SCRAMs of the same kind within 10 minutes (energy, steam and waste excluded) need a manual start. A reactor that is not formed yet when the program starts (for example while the server is still loading the chunks) does not need one. A trip is cleared as soon as the reactor is running again with every limit fine. The turbine energy limit works as a simple load control: when nobody uses the power the reactor stops and starts again when the turbine has room.

While the reactor is stopped, the state shows why. "SCRAM: ..." means the cause is still there, and the line below says what it waits for (for example "waiting for: turbine energy 90%, resumes at 70%"). Once the cause is gone but another limit still holds the reactor back, the state switches to "WAITING: ..." with that limit, and the line below names the original SCRAM. A limit that is hit while the reactor is not running is logged as "blocked" instead of "SCRAM". After a program start in auto mode without a SCRAM (for example after a server restart) the state is "WAITING: ..." with the limit that holds the reactor back, and the line below says whether it starts on its own.

"Stop" (remote, X on the computer) switches the reactor off for good, it does not restart until it is started again. It always sends a SCRAM, even when the last reading said the reactor was off. SCRAM in the reactor GUI or a redstone stop counts as "stop" too, starting it in the GUI switches the program back to automatic.

The safety checks start right after boot, before the update check and before the group question. If the screen or the network part of the program crashes, it is restarted and the error goes to the event log, while the safety checks keep running. Ctrl+T ends the program and SCRAMs the reactor; with mode automatic it starts again by itself once the program runs again. If the program fails as a whole, it SCRAMs the reactor and reboots after 5 seconds.

### Power usage

The turbine has no method for its output, so the computer works it out: usage = power produced minus the change of the turbine's stored energy, averaged over 5 seconds. It is shown as "used" on the computer, "Prod / Used / Net" in the remote and "Usage" and "Net" in the title line of the display. It only counts power taken from the turbine itself, not from an energy cube or induction matrix behind it.

### Matrix on the reactor computer

The usual way is a computer of its own for the matrix (see [induction matrix](#induction-matrix)). An Induction Port that is connected with a wired modem to the fission or the fusion computer is read there as well: the values go out in its status (`matrix`), into the diagnostics and the gateway details ("battery ..."), and the power display uses them when no matrix computer answers.

### Backup for fusion

With "Backup for fusion" on (setting `backup`, `set backup on`, off by default) the fission reactor only runs while no fusion reactor in the group burns. It listens to the fusion status broadcasts; while one reports that it is ignited, the fission reactor is shut down with the state `STANDBY: fusion <name> is burning` (yellow, no alarm). When the fusion reactor loses ignition or has not been heard for 15 seconds, the fission reactor starts again after the restart delay, as long as auto restart is on and every safety rule is fine. A manual start is held back the same way while a fusion reactor burns; switch the setting off to run both.

### Computer keys

S start, X stop, B burn rate, A auto restart on/off, L limits, P upload log, N name, G group, U update, Ctrl+T end the program (SCRAMs the reactor). The screen shows the state, all values and the last events, which are also written to `/fission.log`.

### Logs

Events go to `/fission.log`, and every 10 seconds a line with all values (mode, temperatures, burn rate, fill levels, boil rate, production, usage, energy, read time and SCRAM reason) goes to `/fission_data.csv`, a few hours per file before it moves to `.old`. "Upload log" in the reactor's remote menu, or P on the computer, puts the settings, the current values, both event logs and the newest part of the data log on pastebin and shows the code (also under M in the remote).

### Remote

Reactors show up at the top of the remote's list, displays at the bottom with their version and view, and they can be switched to another view, updated, rebooted and renamed from there. Displays use the rednet protocol `display` (or `display:<group>`) and send their status every minute. They know `status`, `update`, `reboot`, `name`, `view` and `diag`.

Reactors in the list show state, temperature, burn rate, turbine energy and production. The reactor menu has start, SCRAM / stop, burn rate, auto restart, safety limits, events, rename, update and reboot.

Fission reactors use the rednet protocol `reactor` (or `reactor:<group>`, the name stayed so old and new devices keep talking). They broadcast `{ type = "status", kind = "reactor", state, detail, mode, reactor, boiler, turbine, events, ... }` every half second and right after every command. Commands use the same format as for turtles: `status`, `start`, `stop` (alias `scram`), `burn` (`value`), `set` (`key`, `value`), `config`, `name` (`value`), `update`, `reboot`, `log`, `diag`.

Energy values are shown in FE. If they are 2.5 times off compared to the turbine GUI, the conversion in `toFE` in `fission.lua` needs adjusting.

The program was called `reactor.lua` before 1.27.0. An old reactor computer updates itself into `fission.lua`: the small `reactor.lua` that comes with the update points `/startup.lua` to `fission` and starts it, `fission.lua` then deletes it and renames `/reactor.log` and `/reactor_data.csv`. `install.lua reactor` still works and installs `fission`.

## Fusion control

A computer next to a Mekanism fusion reactor watches it and sets its injection rate. Put it against the Reactor Logic Adapter or a Reactor Port, or connect one of them with a wired modem; a turbine valve on the same wired network is shown too (for a water cooled reactor). Add a wireless or ender modem for the remote and the gateway. Then run:

```
wget run https://raw.githubusercontent.com/tobfal/cc-control/main/install.lua?t=1 fusion
```

The program reads plasma and case temperature, ignition temperature, injection rate and the minimum rate that keeps the reaction going, deuterium, tritium and D-T fuel, water and steam, energy buffer, production and the hohlraum. A computer cannot ignite the reactor, that still needs the laser. States: `RUNNING`, `NOT IGNITED` (injection set, waiting for the laser), `STOPPED` (injection 0), `LOW FUEL` (D-T fuel below "Warn at fuel", default 10 %, and deuterium or tritium too, so a reactor fed with D-T fuel directly does not count as low), `SAVING FUEL` and `IGNITION LOST` (it burned and went out while the injection was still on, red, raises a gateway alarm).

"Save fuel when full" (off by default) lowers the injection to the minimum rate plus 2 when the energy (of the turbine if one is connected, else of the reactor) reaches "Save fuel at energy" (95 %) and goes back to the full rate below "Full rate again at" (50 %). `stop` sets the injection to 0 and remembers the rate, `start` sets it again; without injection the plasma cools down and the reactor has to be ignited with the laser again. A rate changed in the reactor GUI is taken over as the new rate. Injection rates are even numbers from 0 to 98, odd values are rounded up.

### Laser

A Mekanism Laser Amplifier connected to the computer (wired modem or directly next to it) shows up with its charge, threshold and redstone control. The computer cannot tell the laser to fire, but the laser fires on a redstone signal when its redstone control is "High". The program gives that signal on the side the laser touches the computer, or else through a CC:Tweaked Redstone Relay on the wired network next to the laser (on all sides of the relay, or only on the side in the setting `fusion.laserSide`, set with `set fusion.laserSide left` in the shell). `laser` (remote "Fire laser", gateway `Moon Fusion laser`, key I) checks that the reactor has a hohlraum and that it is full (10 D-T fuel, read from the item components of `getHohlraum`; `laser force` fires anyway), sets the redstone control to High if it is something else, fires until the reactor is ignited or 10 seconds have passed and switches the signal off again. Without any redstone path it switches the laser's redstone control to "Disabled" instead, so the laser fires its charge at once, and sets it back to "High" afterwards (also after a restart in between). The hohlraum still has to be put in by hand, it must be filled with D-T fuel and is used up by the ignition.

Keys on the computer: R injection rate, S start, X stop, I fire laser, F save fuel on/off, L limits, P upload log, N name, G group, U update. Events go to `/fusion.log`, every 10 seconds a line with all values to `/fusion_data.csv`. Ending the program leaves the injection rate as it is.

Fusion reactors use the rednet protocol `fusion` (or `fusion:<group>`) and broadcast `{ type = "status", kind = "fusion", state, detail, target, stopped, throttled, saveFuel, fusion, turbine, events, ... }` every second and right after every command. Commands: `status`, `start`, `stop`, `injection` (`value`, aliases `rate` and `burn`), `laser` (alias `ignite`, `force`), `set` (`key`, `value`), `config`, `name`, `update`, `reboot`, `log`, `diag`. In the remote they are listed under Reactors next to the fission reactor, with start, fire laser (while not ignited, with the laser charge), injection rate, save fuel, limits, events, log, rename, update and reboot. While it burns, stop is the last entry and asks first, with "No" preselected, since a stopped reactor needs a new hohlraum.

## Power display

The power view of the [display](#display) (key `fission`, `reactor` still works as a name, "Power" in the view chooser) shows the whole power setup (5x3 monitor or bigger is best):

```
wget run https://raw.githubusercontent.com/tobfal/cc-control/main/install.lua?t=1 display fission
```

The top row has four boxes: production of all reactors, usage, net and the battery with a fill bar. With an [induction matrix](#induction-matrix) the usage is the matrix output and net is input minus output, with the time until the battery is full or empty; without one and without a fusion reactor the usage is the one measured at the fission turbine ([power usage](#power-usage)), and with a fusion reactor but no matrix no usage is shown. Below are graphs for production, usage and battery fill (sampled every 10 seconds, kept 2 hours and saved to `/reactordisplay.dat`) and one card per reactor, fusion first: name, state in color (red blinking on SCRAM), production and the main values (fission burn rate, temperature, damage, fuel, waste and turbine energy; fusion injection, plasma, case, fuel and laser) with a production graph. Tap a card for the details of that reactor, `[ Back ]` in the title goes back. The details show the state and what the reactor waits for, three panels and four graphs next to its event list: reactor, boiler and turbine with all values and fill bars, graphs for temperature, burn rate, production and turbine energy for a fission reactor; plasma, ignition and case temperature, injection and cooling, then hohlraum, deuterium, tritium and D-T fuel, then production and the laser, with graphs for plasma and case temperature, injection and production for a fusion reactor. The display only shows, control the reactors with the remote or their computers. Keys on the computer: Q quits, U updates now, G changes the group.

## Induction matrix

A computer with a wired modem on an Induction Port of a Mekanism induction matrix and a wireless or ender modem watches the battery:

```
wget run https://raw.githubusercontent.com/tobfal/cc-control/main/install.lua?t=1 matrix
```

It reads fill level, stored energy and capacity, the last input and output per tick, transfer cap, size, cells and providers. Input and output jump from tick to tick (a Flux Network does not deliver evenly), so the status carries their average over the last 10 seconds (`input`, `output`, `net`) besides the newest reading (`inputNow`, `outputNow`); a single failed reading keeps the average for up to 10 seconds instead of showing nothing. States: `CHARGING`, `DISCHARGING`, `IDLE`, `FULL`, `LOW` (below "Warn below", default 10 %, orange, gateway alarm) and `EMPTY` (red, gateway alarm); `NOT FOUND` while no port is connected. The detail says how long until the matrix is full or empty. If the port answers with fill level and capacity but without input and output (seen after a server restart), the detail says so, the computer binds the port again every 30 seconds and the diagnostics list the methods the port offers under "port methods". Events (found, lost, low, empty, full, ok again) go to `/matrix.log`, the values every 10 seconds to `/matrix_data.csv`. It uses the rednet protocol `matrix` (or `matrix:<group>`) and broadcasts `{ type = "status", kind = "matrix", state, detail, matrix, lowWarn, events, ... }` every 2 seconds and right after every command. Commands: `status`, `set` (`lowWarn`), `config`, `name`, `update`, `reboot`, `log`, `diag`. Keys on the computer: W warn level, P upload log, N name, G group, U update. In the remote it is listed under Storage with its fill level.

The usage is exact when one power network leads from the reactors into the matrix and a second one from the matrix to all consumers (for example two Flux Networks), because then the matrix output is everything that is used.

## ME bridge

A computer next to an Advanced Peripherals ME Bridge, with a wireless or ender modem, works as a backend for the ME network. The ME Bridge must be cabled to the ME network like any other device and uses a channel.

```
wget run https://raw.githubusercontent.com/tobfal/cc-control/main/install.lua?t=1 mebridge
```

The program is built from capabilities in the `CAPS` list of `mebridge.lua`. Each one has a `key`, an `interval` in seconds and a `run` function, and optionally `lines` for the computer screen; new features are added there.

- **storage** (every 5 s): network online, stored energy, capacity, average input and usage in AE, used share of item, fluid and chemical storage and of external storage (storage buses), busy crafting CPUs. Without a crafting CPU (0 CPUs, shown orange) and patterns nothing can be crafted, so stock keeping needs both.
- **items** (every 10 s): amounts of all watched and stocked items, with the change per hour over the last hour (shown after 2 minutes).
- **stock** (every 30 s): keeps a minimum amount of an item. When there is less, it asks the ME system to craft the missing amount, or at most the batch size if one is set. It does not ask again while that item is being crafted. A failed request (no pattern, missing ingredients) is logged once and then again every 10 minutes while it keeps failing.

Watched items and stock rules are saved in the setting `me.items`. The bridge is looked up again every 5 seconds if it is missing, so it can be broken and placed again while the program runs. ATM10 ships the new names (peripheral types `me_bridge`, `storage_bridge`, `multi_drive`; items carry `count` and a `displayName` in brackets; storage size comes from `getMaxItemStorage`). Both the new Advanced Peripherals method names (`getItems`, `getStoredEnergy`, `isCrafting`, ...) and the older ones (`listItems`, `getEnergyStorage`, `isItemCrafting`, ...) work. "Upload log" also writes the bridge's method list, the first item of the item list and the crafting CPUs, so the API in use can be checked.

- **chest** (every 5 s): empties the turtles' ender chest into the ME system and keeps fuel in it, see below.
- **top** (every 60 s): number of item types, total item count and the 15 most stored items, for the ME display.

### Turtle chest

The simplest setup puts an ender chest of the turtles' frequency (a second one with the same colors works) directly against the ME Bridge, on any side. No cable is needed: the bridge reaches it by direction (up, down, north, south, east, west). The program probes the six sides of the bridge once a minute and uses the one inventory it finds there; with several, pick the side with T or in the remote. Remove any import bus on that chest, it would also pull out the fuel.

Alternatively the chest can be anywhere on a wired network: a full block wired modem next to the chest, a wired modem on the ME Bridge, and networking cable from both to the ME computer (right-click each modem so it turns red). The bridge has to be on that cable itself, because it only reaches inventories by name on the same wired network. An ender chest found on the cable is preferred over the side probe.

Every 5 seconds it imports everything in the chest into the ME system, except the fuel item (coal by default): it keeps 128 of that in the chest for the turtles' "Fuel from chest", imports any surplus and exports more from the ME system when it gets low. On the cable the computer reads the chest and moves exactly what is needed. Next to the bridge the computer can not read the chest, so the fuel lives in the first slots (two stacks for 128): every 5 seconds the bridge imports the other slots one by one, and once a minute it imports the whole chest, fuel included, and exports the fuel amount again, which puts it back into the first slots. Fuel the turtles mined themselves counts as imported. Imported amounts per item, total imported and fuel sent are counted since the program started. Next to the bridge the import itself does not see item names, so the per-item amounts come from the turtles instead: the computer listens to their status messages and adds what they report as unloaded since the last message (trash is not counted there). If the bridge can not reach the chest or the ME system does not take everything, the state turns to "TURTLE CHEST PROBLEM" and the reason is logged once.

Computer keys: F find an item, W watch or unwatch, S stock rule (minimum, 0 = off, optional batch size after a space, e.g. `500 64`), C craft now, T turtle chest (side of the bridge like `up` or `north`, a peripheral name on the cable, empty = automatic, off = off, then the amount of fuel to keep), P upload log, N name, G group, U update. Items can be given as part of the name (a list to pick from appears when there are several) or as the full id like `minecraft:iron_ingot`.

In the remote, the Storage group shows each bridge with state (online, low stock, ME offline, no bridge), item storage, energy and CPUs. Its menu starts with "Find item" (search by name or id, shows the 20 largest matches, `+` marks craftable ones), then all watched and stocked items with amount and minimum (orange when below), then events, upload log, rename, update and reboot. An item opens a menu with watch or stop watching, keep in stock and craft now.

ME bridges use the rednet protocol `me` (or `me:<group>`) and broadcast `{ type = "status", kind = "me", found, online, state, storage, items, events, ... }` every 5 seconds and right after every command. Commands: `status`, `find` (`value`, answers with `results` and `total`), `watch` and `unwatch` (`name`), `stock` (`name`, `min`, optional `batch`; `min` 0 removes the rule), `craft` (`name`, `count`), `chest` (`value`: peripheral name, empty = automatic, `off`), `fuel` (`item`, `keep`), `log`, `diag`, `name` (`value`), `update`, `reboot`. The status also carries `chest` (name, slots, fuel, imported, top imported items), `top`, `types` and `totalItems`. `name` may be part of the item name if it matches exactly one item.

## ME display

The ME view of the [display](#display) shows one ME bridge (made for 143x52 characters at scale 0.5, the same size as the reactor display):

```
wget run https://raw.githubusercontent.com/tobfal/cc-control/main/install.lua?t=1 display me
```

The top shows the state, below are panels for energy (stored, input, usage, net, crafting CPUs), storage (item types, item count, item, fluid, chemical and external storage) and the turtle chest (imported items, last import, fuel sent, slots, fuel level, problems). Below are graphs for item storage, stored AE and items per minute coming from the turtles (every 20 seconds, 2 hours, saved to `/medisplay.dat`), the watched items with amount, minimum and change per hour, the items imported from the turtles, the most stored items and the events. With more than one ME bridge tap `< 1/2 >` in the title. Keys on the computer: Q quits, U updates now, G changes the group.

## Display

One program for every monitor computer (advanced monitor plus wireless or ender modem). It shows one of three views: `turtles` (the [dashboard](#dashboard)), `fission` ([power display](#power-display), `reactor` still works as a name) or `me` ([ME display](#me-display)). The view is kept in the setting `display.view` and survives restarts. To change it, tap `[ View ]` in the title line of the monitor (or press V on the computer) and tap one of the three boxes, or press 1, 2 or 3; without a choice the old view comes back after 60 seconds. The remote ("Show" in the display menu) and the web gateway (`<display> view fission`) change it as well. Only the chosen view runs, so a display costs the same as before and adds no load on reactors or ME bridges, which broadcast their status anyway.

```
wget run https://raw.githubusercontent.com/tobfal/cc-control/main/install.lua?t=1 display [turtles|fission|me]
```

Installing `dashboard`, `reactordisplay` or `medisplay` installs the display with that view. Computers that still run one of the old programs switch to the display on their next update on their own: they keep their view and their startup file is changed to `display`. Displays answer `status` with program `display` and their `view`, and know the command `view` with `value` turtles, reactor or me.

## Web gateway

A computer with a wireless or ender modem connects the devices to the internet through [ntfy.sh](https://ntfy.sh), a free message service. It needs the HTTP API with websockets, which ATM10 servers usually have on:

```
wget run https://raw.githubusercontent.com/tobfal/cc-control/main/install.lua?t=1 gateway
```

On the first start it makes up a random topic like `cc-k3x9...` and shows it with the server on the screen. Whoever knows the topic can read and send commands, so treat it like a password. S sets server, token and topic, T sets a new topic (empty = random), A switches alarms on and off, U updates, Q quits. Subscribe to the topic in the ntfy app or on ntfy.sh to read answers and alarms, and send commands as plain messages to the same topic. The gateway keeps a websocket open, sends each command over rednet like the remote does and posts the answer back. Its own messages carry the tag `gateway` and are not treated as commands. Messages older than two minutes are ignored, so nothing old runs after a reconnect.

Commands:

- `help` lists everything below.
- `list` gives one line per device: state, fuel, ores and position for turtles, burn rate, temperature, damage, turbine energy and production for fission reactors, injection, plasma temperature, fuel and production for fusion reactors, storage and turtle chest for ME bridges. `*` marks devices with an older version.
- `status <device>` gives the details, `raw <device>` the full status as a file.
- `<device> <command> [args]` sends a command. The device is its name (case does not matter, spaces are fine) or `#id`. Arguments follow the remote: `Primus move up 3`, `Base Fission burn 10`, `ME Base craft minecraft:torch 64`, `ME Base chest south`, `Primus set fuelFromChest off`, `Secundus start aside=17` (an idle turtle first moves 17 blocks to its right, negative = left, then starts a new run there, for a line next to an old one). `key=value` works too, and a JSON message like `{"target":4,"command":"burn","value":10}` is sent as it is.
- `diag` collects the diagnostics of all devices (like Remote > A > Upload diagnostics) and posts them as a file `diag.txt`. It waits up to 150 seconds for mining turtles.
- `update` updates the gateway, then every device with an older version.
- `log` sends the gateway log `/gateway.log` as a file. It records start, connections, every command with the first line of its answer, sent messages and errors, and moves to `/gateway.log.old` at 60 kB. If the gateway crashes it logs the error and restarts after 10 seconds.
- `alerts on|off`, `alerts test` sends a test alarm with priority 5 the same way real alarms go out.

Alarms go out when a fission reactor turns red (SCRAM, priority 5), a fusion reactor loses its ignition (priority 4) or runs low on fuel (priority 3), a turtle has a full chest or runs out of fuel, an ME bridge has a problem, or a device stops answering (reactors 30 s, ME bridge 60 s, mining turtle 3 min). Each alarm is sent once, and a short "fine again" follows when the problem has been gone for a minute. Alarms wait 30 seconds after the gateway starts.

An advanced monitor next to the gateway computer (made for a column 1 block wide and 3 high at scale 0.5) shows the connection, version, messages sent today and whether alarms are on, then every device with its state in color (green fine, yellow idle or waiting, orange or red for the same problems that raise alarms, gray for displays and turtles that are off), and below the newest commands with their time. On a small monitor each device gets one line in its state color. The monitor is found on its own, also when it is added later.

ntfy.sh allows 250 messages a day for each IP address, and all computers on the server share one. The gateway counts what it sends and keeps the last 30 for answers and reactor alarms. The count is on its screen and at the end of `list`.

Instead of ntfy.sh the gateway can use an own ntfy server with access control (`auth-default-access: deny-all`, a user with read-write access to the topic and an access token). Press S on the gateway: server address (empty = ntfy.sh), access token (`tk_...`, paste with Ctrl+V) and topic. The token goes into the `Authorization` header of every request and of the websocket. On an own server there is no daily limit. In the ntfy app add the server with your own user and subscribe to the topic.

## Updates

Every device checks for updates on its own: turtles, remote and reactor on every start, displays also every 30 minutes. The check only loads `config.lua` from the `main` branch and compares `config.version`. Only when the version differs does the device ask the GitHub API for the newest commit and download its files from that commit, so all files come from the same state. Every file is checked with `load` and all of them are downloaded before anything is written; `config.lua` is written last. If a download fails, nothing changes. Commits that do not change the version (documentation, for example) therefore never make devices download or reboot.

"Update" on the remote, U on a computer and "Check for updates" in the turtle menu skip the version check and compare every file, so they also fix files that were edited by hand. Without the GitHub API (60 requests per hour, shared by every computer on the server) they fall back to the `main` branch.

If the downloaded `config.lua` does not carry the version the check found (GitHub's cache can lag behind when the API limit forces the fallback to `main`), nothing is written and the update says to try again in a few minutes.

Code shared by all devices lives in `config.lua` (`config.update`, `config.selfUpdate`, `config.programs` with the files of each program). `update.lua` is the turtle front end for it, `install.lua` uses it as well.

## Logs and diagnostics

All times on screens, in logs and in data files are Central European time with summer time switched automatically (last Sunday of March and October), because Minecraft servers usually run on UTC. Another zone is a fixed offset in hours in the setting `time.zone` on that computer, for example `set time.zone 0` for UTC.

### Collected diagnostics

"Upload diagnostics" in the remote's "All devices" menu asks every device the remote knows for a diagnostics text (`diag` command), waits until all have answered (mining turtles answer at their next check-in, Backspace uploads what is there) and puts everything into one pastebin. The code is shown and kept under M.

Every device writes a common part from `config.diagText` in `config.lua`: computer kind (turtle, pocket, computer, advanced or basic), CC version, uptime, Minecraft day and time, real time, group, free disk space, equipped tools on turtles, every peripheral with its types (monitors with size in characters, text scale and advanced or basic, wired modems with every peripheral behind them, inventories with their size) and the files on the computer. Then each program adds its own part:

- Turtles: full status, all settings, inventory, saved run, ores seen in scans and the end of `/miner.log`.
- Fission reactor: mode, state, trip, missing devices, safety settings, all current values, the end of `/fission.log` and of `/fission_data.csv`.
- Fusion reactor: state, target and stopped rate, saving and fuel flags, settings, all current values, the end of `/fusion.log` and of `/fusion_data.csv`.
- ME bridge: state, storage, watched and stocked items, the bridge's methods, the first item of the list, crafting CPUs and the end of `/me.log`.
- Displays: monitor size and scale and every device they show with its last contact.

The remote adds a list of all devices with state, version and last contact, and its last messages. Devices on an old version answer that they do not know `diag`; for them the last status message is included instead.

`/miner.log` records starts, scans, calibration, unloads, resumes and errors. "Diagnostics" in the menu runs `diag.lua`, which lists the equipment, inventory, the geo scanner's methods, cost and fuel, and the result format of `scan`/`scanBlocks` and `chunkAnalyze`, and writes it all to `/diag.log`. In singleplayer both files are in `.minecraft/saves/<world>/computercraft/computer/<id>/` (the turtle shows its id with `id`), on a server in the same folder inside the world directory.
