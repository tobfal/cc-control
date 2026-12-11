# cc-control

ComputerCraft (CC:Tweaked) programs for Tobi's All The Mods 10 server (Minecraft 1.21.1, NeoForge). Everything is Lua and runs inside Minecraft. There is no build step and no local test environment: Tobi tests only in game.

## What is in here

- Strip miner for mining turtles: `startup.lua`, `menu.lua`, `strip.lua`, `nav.lua`, `pos.lua`, `slots.lua`, `tools.lua`, `comms.lua`, `idle.lua`, `log.lua`, `diag.lua`, `update.lua`. Uses an Advanced Peripherals geo scanner, an EnderStorage ender chest for unloading and refuelling, and a wireless/ender modem.
- `remote.lua`: remote control for a pocket computer. Start screen groups Reactors (fission and fusion), Storage, Turtles and Displays; each group opens a list, each device has its own menu. "A" opens "All devices".
- `display.lua`: one program for every monitor computer. Runs one view with `os.run` (`displayHost` table, argument `hosted`): `dashboard.lua` (turtles), `reactordisplay.lua` (fission) or `medisplay.lua` (me), chosen at the monitor (`[ View ]`, key V), by the remote or by the `view` command, kept in the setting `display.view`. A view started on its own while `display.lua` exists sets its view, rewrites `/startup.lua` to `display` and hands over (migration of old installs). `config.programs` gives dashboard, reactordisplay, medisplay and display the same file list.
- `dashboard.lua`: turtles view, big advanced-monitor control center for the turtles.
- `fission.lua`: controller for a Mekanism fission reactor with thermoelectric boiler and industrial turbine (wired modems to the multiblocks, ender modem for rednet). Safety SCRAM rules, auto restart, backup mode (setting `reactor.backup`, stands by while a fusion reactor reports ignition), burn rate, power usage calculation, event log `/fission.log`, data log `/fission_data.csv`, log upload to pastebin. Called `reactor.lua` before 1.27.0; the stub `reactor.lua` in `config.programs.reactor` moves old installs over. Internal names (protocol `reactor`, status kind `reactor`, settings prefix `reactor.`, `reactors` tables) stayed on purpose; only what Tobi sees says fission.
- `fusion.lua`: controller for a Mekanism fusion reactor (logic adapter or port, optional turbine valve). Reads all values, sets the injection rate (even, 0 to 98), start/stop, optional fuel saving at full energy, alarms for lost ignition and low fuel, `/fusion.log`, `/fusion_data.csv`. Fires a connected laser amplifier through redstone (computer side or `redstone_relay`) until it is ignited; the hohlraum is always put in by hand.
- `reactordisplay.lua`: power view (key `fission`, alias `reactor`), advanced-monitor display with production, usage, net and battery boxes, power graphs and one card per fission or fusion reactor; tapping a card shows that reactor in detail (panels, graphs, events), `[ Back ]` returns.
- `matrix.lua`: battery computer for a Mekanism induction matrix (wired modem to an Induction Port, ender modem). States CHARGING, DISCHARGING, IDLE, FULL, LOW, EMPTY, `/matrix.log`, `/matrix_data.csv`, protocol `matrix`.
- `mebridge.lua`: backend for an Advanced Peripherals ME Bridge on the AE2 network (own computer, ender modem). Capabilities in the `CAPS` list (storage, watched items with rates, stock keeping via autocrafting, turtle ender chest import and fuel refill, with the chest directly next to the bridge (addressed by direction, fuel kept in the first slots) or on the wired network, most stored items); supports both the new and the legacy ME Bridge method names. Event log `/me.log`, watched items and stock rules in the setting `me.items`.
- `medisplay.lua`: ME view, advanced-monitor display for one ME bridge (energy, storage, turtle chest, graphs, watched and most stored items).
- `gateway.lua`: web gateway, keeps a websocket to an ntfy.sh topic, runs text commands (`list`, `status`, `raw`, `diag`, `update`, `<device> <command> [args]`) over rednet and posts answers and alarms back. Answers itself on the `display` protocol with program `gateway`. An optional monitor shows connection, device states and the newest commands (`drawMonitor`).
- `install.lua`: `wget run https://raw.githubusercontent.com/tobfal/cc-control/main/install.lua?t=1 [remote|display [turtles|fission|me]|fission|fusion|matrix|mebridge|gateway]` (`reactor` is an alias for `fission`; `dashboard`, `reactordisplay`, `medisplay` install the display with that view). No argument installs the turtle files (`config.files`).
- `config.lua`: defaults, file lists and `config.version`.

README.md documents behaviour, settings, protocols and commands in detail. Keep it in sync with every change. ROADMAP.md lists planned work; remove an entry once it is done.

## Networking

Rednet protocols, each suffixed with `:<group>` when the setting `strip.group` is set (the group works like a password and is shared by all devices):

- `stripminer`: turtles and the dashboard.
- `reactor`: fission reactor computers. Status broadcast every 0.5 s and right after each command.
- `fusion`: fusion reactor computers. Status broadcast every second and right after each command.
- `matrix`: induction matrix computers. Status broadcast every 2 s and right after each command.
- `me`: ME bridge computers. Status broadcast every 5 s and right after each command.
- `display`: displays and the web gateway answer `status`, `update`, `reboot`, `name` (displays also `view`) here and announce themselves every 60 s.

Commands are `{ type = "command", command, target, seq, ... }`. Devices answer with `{ type = "ack", ok }` and then `{ type = "result", ok, message }`; `seq` deduplicates resends. A `status` request without `seq` is answered with a status message only.

## Updates

Devices update themselves from GitHub through `config.update(program, force)` in `config.lua`; `config.programs` lists the files of each program, `config.files` those of the turtles. The automatic check only fetches `main/config.lua?t=<epoch>` and compares `config.version`. Only when it differs (or with `force`, used by every manual update) does it ask the GitHub API (`/commits/main` with `Accept: application/vnd.github.sha`) for the newest commit and download from `raw.githubusercontent.com/tobfal/cc-control/<sha>/`; without the API (60 requests per hour, shared by all computers on the server) it falls back to `main` with a `?t=` cache buster. All files are downloaded and checked with `load` before any is written, `config.lua` last. The repository was called `cc-stripminer` before; GitHub redirects the old name.

Every change that devices should pick up needs `config.version` in `config.lua` bumped (patch for fixes, minor for features), otherwise devices never update automatically. The pre-commit hook in `.githooks` refuses commits that change Lua files (except `install.lua`) without a version bump, and checks syntax when `luac` is installed. Activate it once per clone with `git config core.hooksPath .githooks`. Remote, dashboard and displays mark devices with an older version with `*`.

## Conventions

- 4 spaces indentation, English only in code, no comments unless really necessary, no emojis anywhere.
- Commit and push directly to `main` after each change; Tobi wants changes uploaded right away.
- Check every changed file for syntax before pushing (for example with `luac -p` or a Lua 5.x `load`), since there is no other test.
- A loop that drives itself with `os.startTimer` loses its timer when the same coroutine blocks in `http.get`, `sleep` or `read` (they discard other events). Run periodic work from its own coroutine that queues an event, as `gateway.lua` does with `gateway_tick`.
- Mekanism peripheral calls run on the server main thread and each one waits for a tick; read many values in parallel (`parallel.waitForAll`), as `fission.lua` does.
- Energy from Mekanism is converted with `mekanismEnergyHelper.joulesToFE` when that exists; otherwise values are already FE.
- The server clock is UTC. Show and log times with `config.date(format)` / `config.localSeconds()` (Central European time with automatic summer time, or the fixed offset in the setting `time.zone`); programs keep a fallback for an old `config.lua`.
- In ATM10, Mekanism is rebalanced: the fission reactor heats 50,000 mB sodium and gives 5,000 mB steam per mB of fuel (a quarter of the Mekanism wiki values).

## Web gateway for Claude

The gateway runs against Tobi's own ntfy server `https://ntfy.tobfal.at` (on the server `tobfal-at`, ntfy from the official apt repository, config `/etc/ntfy/server.yml`, `auth-default-access: deny-all`, Caddy block `/etc/caddy/ntfy.caddy`). Topic `cc-control`. Users `cc-gateway` (token in game) and `claude` (token for me) may read and write `cc-*` only, Tobi has his own admin user. Server, topic and my token are in the git-ignored file `.gateway` (lines `server=`, `topic=`, `token=`); never commit or paste them.

Send a command: `source <(sed 's/^/G_/' .gateway); curl -s -H "Authorization: Bearer $G_token" -d "list" "$G_server/$G_topic"`. Read answers: `curl -s -H "Authorization: Bearer $G_token" "$G_server/$G_topic/json?poll=1&since=2m"` (one JSON object per line, gateway answers carry the tag `gateway`, files like `diag.txt` come as `attachment.url` and need the same Authorization header).

Server access for me: SSH user `ntfy-ops` (ssh alias `ntfy-ops`, Windows OpenSSH from Git Bash with `MSYS_NO_PATHCONV=1`). sudo only for `systemctl restart|status ntfy`, `systemctl reload caddy`, `ntfy user|access|token ...`, `caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile` and `ntfy-logs [lines]`; `/etc/ntfy/server.yml` and `/etc/caddy/ntfy.caddy` are writable for the group `ntfy-ops`. Never use root on that server.

## Talking to Tobi

German, short, plain prose. No dashes as sentence separators, no colon in the middle of a sentence to introduce explanations, no unnecessary bullet lists. Logs come as pastebin codes. For an overview of the whole setup ask for "Remote > A > Upload diagnostics", which collects the `diag` text of every device (peripherals, monitor sizes, settings, inventories, log ends) into one paste; `pastebin.com/raw/<code>` may be blocked for automated fetches, so open it in a browser if a direct fetch fails.

## Current setup in game

- Fission reactor "Base Fission": 5x5x7, 20 fuel assemblies, sodium cooled, 5x5x7 boiler with 2 superheating elements, 7x7x13 turbine with 18 blades. Max burn rate 20 mB/t gives about 257k FE/t. Computer with wired modems to logic adapter, boiler valve and turbine valve plus an ender modem.
- Turtles "Primus" and "Secundus" mine in the ATM mining dimension in endless line mode. An endless line turns at the world border and continues on a parallel line 17 blocks aside (`nextLine` in `strip.lua`, which starts a new nav frame with a new `startPos`). The mining dimension border is about Z -12000 north of Secundus (reached 2026-12-09) and somewhere past X 19727. Primus mines all ores at Y 110, Secundus coal, fluorite, sulfur and uranium at Y 55.
- Fusion reactor "Moon Fusion" (#9): computer with the logic adapter at the bottom and an ender modem on top, air cooled (ignition 100 MK, max plasma 160 MK, minimum injection 2), no turbine. The logic adapter has no energy methods, so fuel saving has nothing to go by there. A wired modem connects a laser amplifier (2 GFE, redstone control High, no redstone relay, so `laser` fires by switching the control to Disabled and back). Ignited 2026-12-09 and left at injection 98: plasma 7.8 GK, case 2.9 GK, 15.6M FE/t (about 160k FE/t per injection step), deuterium and tritium supply keeps the tanks full. Tobi wants it to burn continuously, fuel does not matter.
- Induction matrix 5x5x5 (1 ultimate provider, ultimate cells), built 2026-12-10. Two Flux Networks: reactors into the matrix, matrix to all consumers, so the matrix output is the total usage. It has its own computer #10 with `matrix.lua` (capacity 41.6T FE, total usage 200k to 340k FE/t on 2026-12-10 and 11; after a chunk load the port can come up with only energy methods, `matrix.lua` rebinds it); `fission.lua` and `fusion.lua` also read an Induction Port on their wired network (status field `matrix`) as a fallback.
- ME computer "ME Base" (#6) with the ME Bridge on its right side and an ender modem; AE2 network without autocrafting yet (0 crafting CPUs). Advanced Peripherals ships the new bridge API (types `me_bridge`, `storage_bridge`, `multi_drive`; items have `count`; `getMaxItemStorage`; this is the AP 0.8 storage bridge, so `importItem(source, filter)` and `exportItem(target, filter)` take the inventory first, as a peripheral name or `@direction` relative to the bridge, `fromSlot`/`toSlot` are 1-based and count defaults to everything; source in the branch `release/0.8-1.21.1`, not `release/1.21.1`). Monitors: reactor display 143x52 and turtle dashboard 164x52 characters at scale 0.5.
