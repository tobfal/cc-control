# Roadmap

Planned work, not started yet.

## Turtles turn at the world border

An endless line currently stops at the world border (Secundus stopped at X 19727). Instead, the turtle should shift sideways by a safe distance, turn around and mine a new line back, so it keeps working without anyone walking out to it.

## ME autocrafting

Stock keeping with minimum amounts is already implemented in `mebridge.lua`, but the AE2 network has no crafting CPU yet. Once a crafting CPU and the patterns are built in game, set up stock rules (for example coal for turtle fuel) and check that crafting jobs start, finish and show up on the ME display and the remote.
