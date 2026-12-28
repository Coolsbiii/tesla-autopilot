# Tesla Autopilot

A real-life-Tesla-style **self-driving mod** for **Vodka Continued 1.1.x** (GTA VI `1.0.2.1` on PC via VODKA). It runs as a VISE package: press one key in any car and the car drives itself along the road, slows for bends, brakes behind traffic, follows your map waypoint to a stop, and draws a Tesla-style driving visualisation with your car, lane lines, nearby vehicles and speed cluster.

Nothing edits a game file. Every effect goes through VISE's Lua API and the game's own natives.

![Tesla Autopilot HUD](docs/hud-preview.svg)

## What it does

- **Autopilot (Alt+P)** — engage in the vehicle you are sitting in. The car steers itself with a pure-pursuit controller aimed at the next road node from the game's road network (`PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING`), driven through the in-game-verified `TASK::TASK_VEHICLE_DRIVE_STRAIGHT_TO_POINT` task. The plan is rebuilt every time a node is reached or the road drifts away, so it follows curves and picks the next branch.
- **Navigate to your map waypoint (Alt+L, on by default)** — put a pin on the map (the game's own waypoint), engage, and the autopilot prefers the road branch that gets you closer to the pin, draws the route in GPS slot 2, shows distance + ETA, and when it gets close it brakes to the mark (`TASK::TASK_VEHICLE_TEMP_ACTION` 27) and ends the trip with "Destination reached." Turn Alt+L off to just cruise the roads.
- **Traffic-aware cruise (Alt+V)** — reads the vehicle pool through VISE's own pool builtins (no raw memory), projects every nearby vehicle into your car's frame, finds the closest car in your lane ahead, caps your speed behind it and brakes when the gap closes. The lead car is highlighted amber in the visualisation and a gap bar fills under it.
- **Cruise speed (Alt+Z / Alt+M)** — 20–180 km/h in 5 km/h steps, saved between sessions. Corners lower the target speed automatically from the steering error.
- **Drive profiles (Alt+B)** — **Chill** (gentler corners, hangs 25 % further back), **Standard**, **Sport** (12 % faster corners, 20 % tighter follow). Saved between sessions; switchable from the overlay window buttons too.
- **Tesla HUD (Alt+Q)** — a dark glass panel bottom-left with a Tesla-style T mark, a top-down driving scene: lane lines that turn blue while Autosteer is active, your car drawn from rounded panels with a light bar, every nearby vehicle as an outlined box in its real relative position, a speed cluster (big speed, gear D/R/P, cruise set speed, autosteer bar, heading compass point), destination distance + ETA, and a top-centre `AUTOPILOT · DRIVING` pill. A **steering wheel icon** beside the wordmark turns with the steering error (crossed out in standby). When engaged the footer shows **trip distance, top speed, profile and road mode**. A top-right **navigation card** appears with a live turn arrow (straight / left / right from the steering error), distance and ETA. After 30 s engaged the banner pulses amber `KEEP HANDS READY`. mph or km/h switchable.
- **Overlay window** — a **Tesla Autopilot** window in VISE's overlay menu with real sliders for cruise speed, follow distance, lane offset, lookahead, arrive radius and HUD scale, the toggles and the buttons.
- **vise-menu page** — **F4 → Extensions & Custom Menus → Tesla Autopilot** with the toggles and actions.
- **Fail-soft fallback** — when no road node answers (off the grid, sparse area), the controller flies straight ahead on the current heading for the lookahead distance instead of giving up. A stuck car (stopped 8 s with a task on) replans, and after 18 s it disengages cleanly. The planner remembers the last node it targeted and drops branches on it, so a dead end cannot make it ping-pong between two nodes.
- **Clean exit** — disengaging or unloading clears the driving task from the ped and stops the GPS route slot. The mod also broadcasts `tesla_autopilot:engaged` / `tesla_autopilot:disengaged` / `tesla_autopilot:log` on VISE's event bus for other scripts.

All settings persist through VISE storage across restarts. Other scripts can drive the mod through exports: `tesla_autopilot.engage`, `tesla_autopilot.disengage`, `tesla_autopilot.status`, `tesla_autopilot.cruise`, `tesla_autopilot.set_destination(x, y, z)` (sets the map pin the autopilot navigates to).

## Requirements

- **Vodka Continued 1.1.x** with **VISE** installed. The launcher can fetch VISE itself (Settings → Game → Quit Game in the pause menu turns it on), or install VISE from <https://github.com/letilav0/VISE/releases>. VISE's Luau runtime (`vise-luau.asi`) and the overlay are required.
- The **VISE Menu** plugin (`vise-menu.asi`, part of the standard VISE install) for the in-game menu page. Hotkeys, HUD and everything else work without it.

## Install

**Windows, one download:** grab `Tesla-Autopilot.zip` from the latest release and extract it into your Vodka Continued folder so that `packages\tesla_autopilot` lands beside `vodka-continued.exe`:

<https://github.com/Coolsbiii/tesla-autopilot/releases/latest/download/Tesla-Autopilot.zip>

1. Close the game and the launcher.
2. Extract **everything** from `Tesla-Autopilot.zip` into the runner folder (the one holding `vodka-continued.exe`): `packages\tesla_autopilot` and `install.ps1`. The installer does it for you:

   ```powershell
   .\install.ps1 -Runner "F:\Games\VODKA" -Force
   ```

3. Start `vodka-continued-launcher.exe`, open **Mods**, confirm **Tesla Autopilot** is switched on, then **Play**.
4. Get in a car and press **Alt+P**. Watch the VISE log for `tesla_autopilot:` lines.

## Controls

| Keys | Action |
| --- | --- |
| Alt+P | Engage / disengage Autopilot |
| Alt+L | Navigate to your map waypoint on / off |
| Alt+C | Clear the map waypoint |
| Alt+Z / Alt+M | Cruise speed −5 / +5 km/h |
| Alt+B | Cycle drive profile: Chill / Standard / Sport |
| Alt+V | Traffic-aware braking on / off |
| Alt+Q | Tesla HUD on / off |

## How the driving works

- **Pure pursuit on road nodes.** Every control tick (5 Hz) the car's position and heading are read; the closest road node ahead is found with `PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING` (out position + road heading); a fan of probe points 14–26 m around that node asks the same native for the next node along each branch. Branches whose road heading disagrees with the travel direction, or that go backwards, are dropped; the rest are scored by straightness minus distance to your waypoint, and the best is the target.
- **Lane offset.** The target is shifted to the right of the road centre line by the lane offset (1.7 m by default, right-hand traffic), so the car sits in its lane, not the middle of the road.
- **Drive task.** The target is handed to the ped with `TASK::TASK_VEHICLE_DRIVE_STRAIGHT_TO_POINT(ped, veh, x, y, z, speed, 2.0, 0, false)` every 200 ms. That native was verified in game: the ped really drives (throttle to the speed, steering to the point). A seated driver with no task brakes harder and harder, so a task is always kept on the ped while engaged.
- **Speed.** Cruise set speed, lowered by steering error (`1 − 0.95·|err|`, never below 35 %), then capped by the lead car when traffic-aware braking is on.
- **Braking.** `TASK::TASK_VEHICLE_TEMP_ACTION(ped, veh, 27, 450)` — the verified full-brake task — is re-issued while a lead is close or while arriving at the destination.
- **Arrival.** Inside the arrive radius at low speed the trip ends: task cleared, GPS route stopped, "Destination reached."

## Files

```text
packages/tesla_autopilot/
  vise.mod.json               VISE package manifest ("vise.mod.v1", version 1.0.0)
  scripts/main.luau           entry: tick loop, hotkeys, menu hooks, cleanup
  scripts/lib/core.luau       safe native wrappers, heading math, road-node + waypoint queries
  scripts/lib/plan.luau       pure planning math: branch score, lane point, lead/limit, compass (no requires)
  scripts/lib/config.luau     defaults, storage, cruise clamps
  scripts/lib/nav.luau        road-node probing, branch scoring, GPS route slot
  scripts/lib/traffic.luau    vehicle pool scan, lead detection, speed/brake limit
  scripts/lib/drive.luau      autopilot state machine, pure pursuit, arrival, stuck watch
  scripts/lib/hud.luau        Tesla HUD drawing, overlay window, vise-menu page
  tests/tesla_autopilot.test.luau  offline tests driven through VISE's fake game
docs/hud-preview.svg          HUD mock for this README
.github/workflows/mod-tests.yml  CI: vise-mod-test + strict Luau validator + latest release
install.ps1                   copies the package into a runner folder
```

## Tests

`packages/tesla_autopilot/tests/tesla_autopilot.test.luau` drives the real package entry through VISE's offline fake game (`vise-mod-test`): load, heading math, branch scoring toward a destination, lane offset, traffic lead + brake limit, Alt+P engaging and issuing the drive task, Alt+Z/Alt+M cruise steps persisted through storage, a waypoint arrival that ends the trip at the mark, disengage clearing the ped's task, and the HUD/traffic toggles. The workflow in `.github/workflows/mod-tests.yml` runs them with `letilav0/VISE/.github/actions/mod-test` and runs the strict Luau validator against the 1.0.2.1 native catalog (the package is staged as a flat scripts folder with VISE's `menu_bridge` beside it, because the validator does not resolve `@/` package requires).

## Notes and limits

- Built against the VISE Luau API and the GTA VI `1.0.2.1` native catalog, written without a Windows machine to run it on: the first launch is the first test. The driving tasks and waypoint natives used here are the in-game-verified ones from VISE's deep RE docs (`docs/re-deep/vehicles-driving-traffic-1.0.2.1.md`).
- Road-node probing relies on `PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING` returning a position + road heading into the two Luau buffers passed to it (`v3,buf,buf,i32->b`). If a build answers false or zeros, the controller logs nothing dramatic and uses the straight-ahead fallback; the HUD's road mode shows `free` instead of `node`.
- The route planner is greedy (one road node ahead, scored by straightness and distance to the waypoint), not a full A* over the whole road graph: it handles normal streets and turns toward the pin, but a maze of one-way alleys or a divided highway can send it looping.
- The mod uses the game's own driving task; the game still decides crash physics. Traffic-aware braking only looks at vehicles in your lane corridor (2.4 m half-width) inside 80 m.
- Road-node positions outside the playable map bounds (X -10156..4712, Y -8574..10742, Z -200..2000) are refused as garbled reads, so a bad out-pointer cannot send the car across the ocean.

## Troubleshooting

| What you see | What it means | Fix |
| --- | --- | --- |
| Alt+P says "Get in a vehicle first." | No vehicle handle from your ped. | Sit in the driver seat, wait a second, press again. |
| HUD road mode reads `free` on open road | `PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING` answered false or a position outside the map. | The car falls back to straight-ahead steering; check the VISE log for `tesla_autopilot:` lines. |
| Car stops at a wall / ped, then quits | Stuck 8 s → one replan, 18 s → disengage. | Steer round the obstacle and press Alt+P again. |
| No map route line | `VISE::_START_GPS_ROUTE` refused (older VISE or mission slot busy). | Navigation still works; the distance/ETA card stays live. |
| HUD missing | `hud.show` off or overlay unavailable. | Alt+Q, or F4 → Extensions → Tesla Autopilot → Tesla HUD. |
- Road-node scanning uses the `buf` out-pointer support added to VISE's Luau native call (ABI 1.1). On a VISE older than that, the call fails cleanly and the car uses the straight-ahead fallback.

## First-run checklist

1. Close the game and the launcher. Install VISE if you have not (the launcher can fetch it, or use <https://github.com/letilav0/VISE/releases>).
2. Extract `Tesla-Autopilot.zip` into the runner folder (the one holding `vodka-continued.exe`). Check that `packages\tesla_autopilot\vise.mod.json` is there.
3. Start `vodka-continued-launcher.exe` → **Mods** → Tesla Autopilot is switched on → **Play**.
4. In the VISE log look for `tesla_autopilot: Tesla Autopilot loaded.`
5. Get in a car on a road and press **Alt+P**. The blue pill appears top-centre, the panel bottom-left shows your car and lanes, and the car pulls away.
6. **Alt+Z / Alt+M** set the cruise, **Alt+V** traffic braking, **Alt+Q** the HUD.
7. Put a pin on the map, press **Alt+L** if needed, engage **Alt+P** — the GPS route draws and the car heads for the pin, stopping at it.
8. **F4 → Extensions & Custom Menus → Tesla Autopilot** for the toggles, or the VISE overlay menu for the **Tesla Autopilot** slider window.

## Changelog

- **1.2.0** — drive profiles Chill / Standard / Sport (Alt+B, overlay buttons, persisted) scaling cornering speed and follow distance; trip meters under autopilot (distance + top speed) and profile label in the HUD footer; steering wheel icon beside the wordmark turning with the steering error, crossed out in standby; profile test and Alt+B cycling test.
- **1.1.1** — loop avoidance on destination trips (recent road nodes are remembered and skipped, history resets on a new pin); arrival pull-over: the last few metres aim at the shoulder beside the road node when that spot stays inside the arrive radius; standstill gap widened to 0.75 m so a close lead car is a clean stop; plan test for the visited filter.
- **1.1.0** — pure planning module `plan.luau` (branch scoring, lane point, traffic lead/limit, corner cap, compass) with the tests driving it directly; planner remembers the last road node so a dead end cannot ping-pong; HUD additions: Tesla T mark, heading compass readout, gear D/R/P from the signed speed vector, top-right navigation card with live turn arrow (straight/left/right), pulsing `KEEP HANDS READY` nag after 30 s engaged; cruise changes logged; `tesla_autopilot:*` events emitted on VISE's event bus.
- **1.0.0** — first release: Autopilot engage/disengage on Alt+P, road-node pure-pursuit steering with branch scoring, cruise speed with corner slowdown, traffic-aware braking off the VISE vehicle pool, map-waypoint navigation with GPS route + arrival stop, Tesla-style HUD (top-down car, lane lines, projected vehicles, speed cluster, cruise, autosteer bar, distance/ETA, state pill), overlay settings window, vise-menu page, storage persistence, exports, offline tests and CI.

## License

MIT. See `LICENSE`.
