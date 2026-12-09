# Roadmap

Planned work, not started yet.

## ME autocrafting

Stock keeping with minimum amounts is already implemented in `mebridge.lua`, but the AE2 network has no crafting CPU yet. Once a crafting CPU and the patterns are built in game, set up stock rules (for example coal for turtle fuel) and check that crafting jobs start, finish and show up on the ME display and the remote.

## Fusion display view

A `fusion` view for `display.lua` like the fission view: plasma and case temperature against the ignition temperature, injection rate, fuel tanks, energy and production with graphs and the event list. Wait until the fusion controller has run in game, so the panels can use the real values from its diagnostics.
