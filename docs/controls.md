# Controls

Part of the Von City agent docs; the index lives in `AGENTS.md`. Read only the
module your task needs, and trust the code over stale prose. Rule cross-references
like "see the ... rule" may point into a sibling module under `docs/`.

Desktop:

| Input | Action |
| --- | --- |
| `WASD` / arrows | Move on foot; throttle + steer while driving |
| Mouse | Aim (crosshair in world space) |
| Left mouse | Fire weapon / punch |
| `Shift` | Sprint |
| `1`–`4` | Select weapon |
| `Q` (tap) | Cycle to the next weapon. Every real change flashes a bottom-centre black card with the weapon icon + name. |
| `Q` (hold) | Open the radial weapon wheel: the live game blurs and slows, and the pointer (or WASD/arrows/right stick when the mouse is still) highlights a sector. Release Q to equip it; Esc or losing focus cancels. |
| `F` | Enter/exit a car. Alongside a slow car it boards immediately; otherwise it auto-runs to the nearest enterable car within 40% of the view radius (toward its nearest side, steering around walls/props/cars) and boards on arrival. Pressing `F` again cancels the run. Next to a curb-parked car it opens the hijack minigame instead: slide left edge to right edge 3 times (mouse drag / touch drag, or mash the action) to smash the window, then hit the action (left click / `Space` / `F` / gamepad `A` / touch tap) while the orbiting dot is in the green arc, eight stages to steal it; three misses locks it for a few seconds, `Esc` cancels. |
| `E` or `F1` | Toggle runtime map editor |
| `/` | Open the runtime console (`set_time morning\|noon\|sunset\|sunrise\|night`, `time`, `show_coords [on\|off]`, `fraps [on\|off]`, `dev_mode [on\|off]`, `quality [low\|medium\|high]`, `clear`, `help`); `Esc` closes |
| `Ctrl+C` | While `dev_mode` is on and a pedestrian/car readout is shown: copy that readout to the OS clipboard. Text fields (console, editor) keep their own Ctrl+C. |
| `Left click` / `Ctrl+click` (dev mode) | On a hovered **building**: export/apply its wall texture sheet (`user://building_textures/…`; a painted `albedo.*` is applied on the next click). `Ctrl+click` re-exports `base.svg` (never touches `albedo.*`). `X` clears the texture (files kept), `O` opens the folder. Clicks are ignored while the map editor is editing or the console is open, and a consumed click does not fire the weapon. |
| `Esc` | Pause menu. Freezes the game, blurs the screen, shows the city map at the player's position (drag / WASD scroll, wheel or `−`/`+` zoom). Click the map to drop a waypoint: an A* route over the street network is drawn, ending at the closest reachable street access, and the same yellow route appears on the HUD minimap while playing. `Esc` or **RESUME** closes. Also opens automatically when the window/tab loses focus. Disabled while the runtime map editor is active (there `Esc` leaves the editor). |
| `Enter` / `Space` | On the death screen: **PLAY AGAIN**, respawning at the run's spawn point with full HP (no city rebuild). |

Gamepad (partial support in `player.gd` / `car.gd`): left stick move (screen-aligned),
right stick aim, `B`/shoulders sprint, right trigger fire, `X` punch, `A` enter/exit car
(mirrors `F`, including the auto-run), `Y` cycle weapon, `Start` pause. Driving: right
trigger accelerate, left trigger brake/reverse, left stick steer. The camera/aim follow
the right stick while the gamepad is the freshest input (last-input-wins vs the mouse).

Touch (auto-enabled on first touch, or `-- --touch`): on foot the left side is a floating move stick
(screen-aligned); a second floating aim stick in the
bottom-right corner faces the player where it points and **auto-fires while deflected**
(as if the shoot button were held; unarmed it throws punches); the rest of the right side
taps to fire once and swipes to look; on-screen `RUN`, `WPN` and `CAR` buttons. While driving
the sticks are replaced by hold-to-drive buttons: `<` `>` steering bottom-left, `^` gas / `v`
brake bottom-right (also clickable with a mouse on desktop). `CAR`
shares the keyboard `F` behavior, including the auto-run to a nearby car. See
`mobile_controls.gd`.

Map editor (while active): `1` Road, `2` Building, `3` Floor, `4` Prop, `5` Eraser,
`6` Pavement, `7` Island;
`F5` save, `F9` load, `F` fit map, `G` grid snap, `T` sharp road corners, `Z` (hold) axis-locks
the next road segment to horizontal/vertical, `R` rotate prop, right mouse cancels, middle
mouse or `WASD` pans, wheel zooms. Full details are in the header comment of `map_editor.gd`.
