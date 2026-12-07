# Handover cc-control

Übergabe aus einer längeren Chat-Sitzung an Claude Code. Du kennst das Projekt noch nicht, deshalb steht hier alles, was du brauchst, um ohne Rückfragen weiterzuarbeiten. Ergänzend gelten `CLAUDE.md` (Kurzfassung, Konventionen) und `README.md` (Benutzerdoku, wird bei jeder Änderung mitgepflegt).

## 1. Worum es geht

Tobi (Tobias Falkner) betreibt einen All The Mods 10 Server (Minecraft 1.21.1, NeoForge) für Freunde. Dieses Repo enthält ComputerCraft-Programme (CC:Tweaked, Lua, CraftOS 1.9) für seine Basis:

- Strip-Mining-Turtles mit Geo Scanner (Advanced Peripherals), Ender Chest (EnderStorage) zum Ausladen und Nachtanken und Ender Modem für Fernsteuerung.
- Eine Remote auf einem Pocket Computer, die Turtles, Reaktoren und Displays steuert.
- Ein großes Turtle-Dashboard auf einem Advanced Monitor.
- Eine Steuerung für einen Mekanism Fission Reactor mit Thermoelectric Boiler und Industrial Turbine.
- Ein Reaktor-Display auf einem Advanced Monitor.

Alles läuft in Minecraft. Es gibt keinen Build, keine Tests im Repo und keinen Emulator. Tobi testet nur ingame. Du kannst also nichts selbst ausprobieren außer Syntax und, wenn du willst, Logik mit gemockten CC-APIs (siehe Abschnitt 10).

## 2. Repo und Einrichtung

- GitHub: `https://github.com/tobfal/cc-control` (öffentlich, Branch `main`). Hieß bis 06.12.2026 `cc-stripminer`, GitHub leitet den alten Namen weiter.
- Lokal: `D:\Projects\cc-control` (`git clone https://github.com/tobfal/cc-control D:\Projects\cc-control`).
- Workflow: nach jeder Änderung `config.version` erhöhen, Syntax prüfen, README anpassen, direkt auf `main` committen und pushen. Tobi will Änderungen sofort oben haben, ohne Branches oder PRs.
- Version aktuell: 1.14.3. Patch für Fixes, Minor für Features.

## 3. Dateien

| Datei | Läuft auf | Zweck |
| --- | --- | --- |
| `startup.lua` | Turtle | sucht Updates, startet Menü |
| `menu.lua` | Turtle | Pfeiltasten-Menü und Einstellungen |
| `strip.lua` | Turtle | der eigentliche Miner (Branch-Modus und Linien-Modus mit Geo Scanner) |
| `nav.lua` | Turtle | Position/Richtung relativ zum Job, speichert für Resume |
| `pos.lua` | Turtle | Weltposition und Weltrichtung |
| `slots.lua`, `tools.lua` | Turtle | Slot-Ordnung, Werkzeugtausch Spitzhacke/Modem/Scanner |
| `comms.lua` | Turtle | Status und Befehle per Rednet während des Minens |
| `idle.lua` | Turtle | beantwortet Befehle im Leerlauf (Move, Go to Y, Settings usw.) |
| `log.lua` | Turtle | `/miner.log`, rotiert nach `.old`, Upload auf Pastebin |
| `diag.lua` | Turtle | Diagnose für Scanner und Ausrüstung |
| `update.lua` | Turtle | lädt geänderte Dateien |
| `config.lua` | alle | Defaults, Dateilisten, `config.version` |
| `install.lua` | alle | Installer, Argument wählt das Programm |
| `remote.lua` | Pocket Computer | Fernbedienung |
| `dashboard.lua` | Computer + Monitor | Turtle-Kontrollzentrum |
| `reactor.lua` | Computer am Reaktor | Reaktorsteuerung |
| `reactordisplay.lua` | Computer + Monitor | Reaktor-Anzeige |

Installation ingame: `wget run https://raw.githubusercontent.com/tobfal/cc-control/main/install.lua?t=1 <ziel>` mit `remote`, `dashboard`, `reactor`, `reactordisplay` oder ohne Argument für Turtles. Der Installer schreibt eine `startup.lua`, die das Programm startet.

## 4. Gemeinsame Mechanik

### Gruppe

Setting `strip.group` (wird von allen Programmen geteilt, Name historisch). Ist sie gesetzt, hängt an jedes Protokoll `:<gruppe>`. Tobis Gruppe ist `tobi`. Ohne Gruppe fragen Programme beim ersten Start danach.

### Protokolle

- `stripminer` für Turtles und Dashboard.
- `reactor` für Reaktor-Computer.
- `display` für Dashboard und Reaktor-Display als Gerät (Update, Reboot, Rename).

### Nachrichtenformat

Befehl: `{ type = "command", command = "...", target = id oder label, seq = zufall, ... }`. Antwort: zuerst `{ type = "ack", id, command, ok }` (ok = Befehl bekannt), dann `{ type = "result", id, command, ok, message, ... }`. `seq` dient zur Deduplizierung, die Remote sendet bis zur Antwort erneut. Ein `status` ohne `seq` wird direkt mit einer Statusnachricht beantwortet (so pollt die Remote alle drei Protokolle per Broadcast).

Statusnachrichten haben `type = "status"`. Reaktoren zusätzlich `kind = "reactor"`, Displays `kind = "display"` und `program = "dashboard"` bzw. `"reactordisplay"`. Die Remote ordnet über Protokoll plus `kind` zu.

### Updates

- `latestSha()` fragt `https://api.github.com/repos/tobfal/cc-control/commits/main` mit `Accept: application/vnd.github.sha`. Danach werden die Dateien von `raw.githubusercontent.com/tobfal/cc-control/<sha>/` geladen, per `load()` geprüft und erst dann geschrieben.
- Wichtig: Die GitHub-API erlaubt 60 Anfragen pro Stunde und IP, und alle Computer auf dem Server teilen sich eine IP. Ist das Limit erreicht, fällt ein manuelles Update (`force`) auf `main` mit `?t=<epoch>` als Cache-Buster zurück. Automatische Checks ohne SHA machen dann nichts.
- Gemerkte SHAs: `strip.remoteSha`, `strip.dashboardSha`, `reactor.sha`, `reactordisplay.sha`. Turtles nutzen `update.lua` mit Dateivergleich.
- Remote, Dashboard und Displays markieren Geräte mit älterer `version` mit `*`. Deshalb muss jede verteilte Änderung `config.version` erhöhen.

## 5. Reaktorsteuerung (`reactor.lua`)

### Hardware ingame

Reaktor "Base Fission" (Computer-ID 4): 5x5x7 außen, 20 Fuel Assemblies in 5 Säulen mit 5 Control Rods, natriumgekühlt. Boiler 5x5x7 mit 2 Superheating Elements direkt über dem Reaktor. Turbine 7x7x13 mit 9 Shafts, 18 Blades, 5 Coils, 7 Condensers. Am Computer hängen per Wired Modem `fissionReactorLogicAdapter_0`, `boilerValve_0`, `turbineValve_0`, oben ein Ender Modem.

### ATM10-Besonderheit

Mekanism ist in ATM10 rebalanced. Pro mB Brennstoff entstehen 50.000 mB heißes Natrium und 5.000 mB Dampf, also ein Viertel der Werte im Mekanism-Wiki. Gemessen bei 20 mB/t: Heating Rate 999.857 mB/t, Boil Rate 99.984 mB/t, Produktion 257.101 FE/t, Temperatur 411,6 K. Die Turbine könnte bis 565.217 mB/t Dampf und 1,45 Mio FE/t, sie ist also stark überdimensioniert.

### Ablauf

`parallel.waitForAny(controlLoop, netLoop, uiLoop)`:

- `controlLoop`: alle 0,2 s `tick()`, alle 0,5 s Status-Broadcast, alle 10 s eine Zeile in `/reactor_data.csv`.
- `netLoop`: Rednet-Befehle.
- `uiLoop`: Terminal-Anzeige und Tasten (S Start, X Stop, B Burn Rate, A Auto Restart, L Limits, P Log hochladen, N Name, G Gruppe, U Update). Prompts nutzen `read()`, das blockiert nur diese Coroutine.

`sample()` liest 27 Werte parallel mit `parallel.waitForAll`, weil jeder Mekanism-Peripheral-Aufruf auf einen Server-Tick wartet. Seriell dauerte ein Durchgang über eine Sekunde, parallel etwa 100 ms (wird als `sampleMs` mitgeschickt und als "read" angezeigt). Alle Aufrufe laufen über `invoke`/`call` mit `pcall`, fehlende Peripherals liefern `nil`.

Energie wird über `toFE()` umgerechnet: gibt es `mekanismEnergyHelper.joulesToFE`, wird es benutzt, sonst sind die Werte schon FE. Die angezeigten 257k FE/t passten zu Tobis Erwartung, eine ausdrückliche Bestätigung gegen das Turbinen-GUI steht aber noch aus.

### Sicherheitsregeln

`RULES` in fester Reihenfolge, die erste zutreffende löst SCRAM aus. Jede Regel hat `trip` und ein separates `ok` mit Hysterese.

| key | SCRAM wenn | wieder ok wenn | Besonderheit |
| --- | --- | --- | --- |
| reactor | Reaktor nicht gefunden/geformt | gefunden | latch |
| damage | Schaden > maxDamage (0) | Schaden <= maxDamage/2 | latch |
| temp | > maxTemp (1000 K) | < maxTemp - 200 | |
| coolant | kaltes Natrium < minCoolant (20%) | > min + 20 Punkte | |
| heated | heißes Natrium im Reaktor > maxHeated (80%) | < max - 30 Punkte | |
| boiler | Boiler fehlt | wieder da | nur wenn je gesehen |
| water | Boilerwasser < minWater (20%) | > min + 20 Punkte | nur mit Boiler |
| steam | Boilerdampf > maxSteam (90%) | < max - 30 Punkte | load, nur mit Boiler |
| turbine | Turbine fehlt | wieder da | nur wenn je gesehen |
| energy | Turbinenspeicher >= maxEnergy (95%) | <= resumeEnergy (70%) | load, nur mit Turbine |
| waste | Waste >= maxWaste (90%) | < max - 30 Punkte | load |

`latch` heißt, es braucht einen manuellen Start. Nicht-`load`-Regeln zählen mit, drei SCRAMs in 10 Minuten machen den Trip ebenfalls latched. `load`-Regeln sind normale Lastregelung und zählen nicht.

Alle Grenzwerte liegen in Settings mit Präfix `reactor.` und sind über `LIMITS` (Liste mit `kind`: bool, seconds, temp, damage, fraction) per Terminal und Remote änderbar. `applySetting` akzeptiert Prozent (90) oder Bruch (0,9) für `fraction`.

### Modus

`reactor.mode` ist `auto` oder `off` und wird gespeichert.

- `auto`: Programm will den Reaktor laufen lassen. Nach einem nicht-latched Trip startet es neu, sobald alle Regeln ok sind und `restartDelay` (10 s) vergangen ist, sofern `autoRestart` an ist.
- `off`: startet nie selbst. SCRAM-Regeln greifen trotzdem.
- Externe Änderungen werden erkannt (`expected` merkt sich eigene Aktionen 5 s lang): Start im Reaktor-GUI setzt `auto`, SCRAM im GUI oder per Redstone setzt `off`.
- Nach einem Neustart des Computers mit `mode = auto` und stehendem Reaktor entsteht ein Trip `idle` ("waiting to start"), der über die normale Restart-Logik startet.

### Verbrauch

Die Turbine meldet keinen Abfluss. `trackUsage` rechnet über ein 5-Sekunden-Fenster: Verbrauch = integrierte Produktion minus Änderung des gespeicherten Stroms, geteilt durch Ticks. Strom aus nachgeschalteten Speichern (Energy Cube, Induction Matrix) sieht das nicht.

### Befehle

`status`, `start`, `stop` (Alias `scram`), `burn` (`value`), `set` (`key`, `value`), `config` (liefert `list` mit key, label, value, hint), `name`, `update`, `reboot`, `log`. Nach jedem Befehl wird sofort ein Status gebroadcastet.

### Status-Felder

`state` (fertiger Text wie "RUNNING", "SCRAM: turbine energy full 95%", "STOPPED"), `stateColor`, `detail` ("restart in 7s", "waiting for: ..."), `mode`, `autoRestart`, `reactor {online, active, temp, damage, burn, actual, maxBurn, heating, fuel, coolant, heated, waste, forceDisabled}`, `boiler {online, boil, maxBoil, temp, water, steam, heated, cooled}`, `turbine {online, production, maxProduction, flow, maxFlow, energy, stored, capacity, steam, usage}`, `events` (die letzten 12, je `t`, `text`, `color`), `sampleMs`, `version`, `label`, `time`. Füllstände sind Brüche 0..1, Schaden ist Prozent 0..100.

### Logs

`/reactor.log` (Events, rotiert bei 64 KB) und `/reactor_data.csv` (alle 10 s, rotiert bei 192 KB, Spalten siehe `DATA_COLUMNS`). `uploadLogs()` baut `/upload.log` aus Einstellungen, aktuellen Werten, beiden Event-Logs und den letzten 160 KB CSV und lädt per eingebautem `pastebin put` hoch. Die Zeitstempel kommen aus `os.epoch("local")` des Servers und liegen eine Stunde hinter Tobis Zeit (Server auf UTC, Tobi in Europe/Vienna).

### Letzte Log-Auswertung

Basis-Verbrauch meist 80 bis 1.000 FE/t mit Spitzen bis etwa 118.000. Der Turbinenspeicher fasst 4,08 Mrd FE, ein Lauf mit 20 mB/t füllt ihn von 76% auf 95% in etwa 2,5 Minuten, danach steht der Reaktor bei dem Verbrauch rund 14 Stunden, bis 70% erreicht sind. Das ist so gewollt.

## 6. Reaktor-Display (`reactordisplay.lua`)

Advanced Monitor mit Textgröße 0,5, gedacht ab 5x3 Blöcken, passt sich aber an. Zeichnet in ein `window` und schaltet es erst nach dem Zeichnen sichtbar (kein Flackern). Oben Name, Reaktor- und Display-Version, Uhrzeit, darunter der Status als Farbbalken (blinkt rot bei rotem SCRAM). Dann drei Panels (Reaktor, Boiler, Turbine mit Usage und Net), vier Graphen (Temperatur, Burn Rate, Produktion und Verbrauch auf gemeinsamer Skala) mit 2x3-Pixel-Zeichen, rechts die Events. Historie alle 10 s, 720 Punkte, gespeichert in `/reactordisplay.dat`. Bei mehreren Reaktoren wechselt ein Tipp auf `< 1/2 >` im Titel. Neu zeichnen bei jedem Status des angezeigten Reaktors und jede Sekunde. Tasten am Computer: Q beenden, U Update, G Gruppe.

## 7. Remote (`remote.lua`)

- Startseite ist eine Übersicht mit drei Gruppen (`CATEGORIES`): Reactors, Turtles, Displays. Jede zeigt Anzahl, Zustände (Probleme zuerst, über `countText`) und eine dritte Zeile (Reaktoren: Summe Produktion/Verbrauch/Netto, sonst Versionsstand).
- Enter oder Tippen öffnet `categoryList`, von dort `openDevice` → `reactorMenu`, `displayMenu` oder `turtleMenu`.
- `choose(title, source, info, hint)` nimmt Optionen als Tabelle oder Funktion. Die Menüs übergeben Funktionen, damit Einträge wie "Auto restart: on" bei jedem Neuzeichnen aktuell sind. `info` ist ebenfalls eine Funktion und liefert Live-Zeilen.
- Jobs: `startJob(id, command, extra, label)` verschickt mit dem Protokoll des Geräts und sendet bis zum Ack erneut. `finish` zeigt Toast und Ergebnis und fordert danach sofort einen frischen Status an. `waitJob` blockiert für Abfragen wie `config`.
- "A" öffnet "All devices": Update outdated und Update all über alle Gerätearten, Pause/Continue für Turtles, Upload all logs für Turtles und Reaktoren, Reboot all displays, Messages.
- Weitere Tasten auf der Startseite: M Nachrichten, U Remote updaten, G Gruppe, R neu abfragen, Q beenden.
- Offline-Grenzen: Reaktor 15 s, Display 150 s (Displays melden sich nur jede Minute).

## 8. Turtle-Dashboard (`dashboard.lua`)

Großes Kontrollzentrum für alle Turtles einer Gruppe auf einem Advanced Monitor. Seit 1.14.0 beantwortet es zusätzlich auf dem Protokoll `display` die Befehle `status`, `update`, `reboot`, `name` und meldet sich jede Minute. Details in der README.

## 9. Turtles (`strip.lua` und Co.)

- Zwei Turtles: Primus und Secundus, beide im ATM-Mining-Dimension im Linien-Modus (`pattern = line`, `geoLength = 0` = endlos), Geo Scanner Radius 8 alle 16 Blöcke.
- Ab 1.14.2 schreibt ein blockierter Schritt Blockname, Grund beim Graben und Bewegen und die Weltkoordinaten in den Log, statt nur "Path blocked".
- Ab 1.14.3 beendet eine endlose Linie an der World Border sauber: `step()` wirft `{ border = true }`, `mineLine()` fängt das ab, loggt es und der normale Rückweg nach Hause mit Ausladen folgt. Secundus hat die Border bei X 19727, Y -4, Z -2646 erreicht. Tobi will ihn danach per Remote (Turtle → Move → L/R) drehen und neu starten.
- Bekannte Grenze: Blöcke, die die Diamant-Spitzhacke nicht abbauen kann (z. B. Allthemodium-Erz), stoppen den Turtle weiterhin mit "Path blocked". Ein Umweg über den Block wurde angeboten, ist aber nicht gebaut.

## 10. Wie ich geprüft habe

Im Repo gibt es keine Tests. Ich habe in der Chat-Sitzung so geprüft:

- Syntax aller Dateien mit Lua 5.x `load()` (über Python `lupa`, `luac -p` geht genauso).
- Logik mit gemockten CC-APIs (`settings`, `peripheral`, `rednet`, `term`, `fs`, `os.clock`, `parallel`): Reaktor-Szenarien wie Lastregelung, Temperatur-Spitzen mit Latch, externer Start/Stop, Schaden, Boiler-Ausfall, Waste, dazu Remote-Menüs mit simulierten Tasten und das Display bei mehreren Monitorgrößen. Die Mocks liegen nicht im Repo. Wenn du sie brauchst, schreib dir eigene in einem Ordner außerhalb des Repos.

## 11. Offene Punkte und Ideen

- FE-Anzeige gegen das Turbinen-GUI bestätigen lassen (`toFE`).
- Zeitzone für Logs und Anzeigen (Server UTC, Tobi UTC+1), angeboten, nicht gebaut.
- Umweg um unzerstörbare Blöcke im Haupttunnel.
- Pastebin-Logs: `pastebin.com/raw/<code>` blockt automatische Abrufe (robots.txt). In der Chat-Sitzung lief es nur über einen Browser. Auf Tobis PC sollte ein normales `curl` funktionieren.
- `remote.lua` ist groß (knapp 1.300 Zeilen). Falls es weiter wächst, über Aufteilen nachdenken. Die Remote lädt aktuell nur `config.lua` und `remote.lua` (`config.remoteFiles`), neue Dateien müssen dort und in der Selbst-Update-Funktion ergänzt werden.

## 12. Umgang mit Tobi

- Er ist Physik- und Mathelehrer in Tirol und Hobby-Entwickler (C#, TypeScript, Python), spielt ohne Cheats und will Spieler auf seinem Server nicht einschränken.
- Antworten auf Deutsch, kurz und direkt, Fließtext statt Aufzählungen, keine Gedankenstriche, keine Doppelpunkt-Konstruktionen mitten im Satz, keine Emojis.
- Code: 4 Leerzeichen, nur Englisch, Kommentare nur wenn wirklich nötig.
- Er schickt Logs als Pastebin-Code und erwartet eine Auswertung mit konkreten Zahlen.
- Er möchte, dass du nicht unnötig nachfragst, sondern Änderungen direkt umsetzt, pushst und kurz sagst, was er ingame tun muss (meist: in der Remote U drücken und betroffene Geräte über "Update" bzw. A → "Update outdated" aktualisieren).
