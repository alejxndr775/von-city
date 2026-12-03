# AGENTS.md — Von City [Prototype]

This is the working map for this repository: what the game is, where things live, how to
run/build it, and the conventions to follow. It is written for AI coding agents and humans.
Keep it current (see [Maintenance](#maintenance-keep-this-file-current)).

_Last verified: 2026-12-03 against the current working tree (latest commit `fb2a07b` plus the v4 map ship: `new_city.json` → `large_city.json` swap, with
substantial uncommitted work present, including the corner-bulb margin fix (bulb extends
past the bite by half the strip width + one sample step), the road 168 tip trim to road 98
and the road 99 → 1680 width match at the 97 elbow (`DEFAULT_MAP_VERSION` 13 → 14),
and including the gzip-inlined single-file web build
(`godot_inline_html.py` now gzip-compresses the WASM/PCK and decompresses them with the
browser's `DecompressionStream`, and the Web preset drops unused fonts/dev scenes:
`von-city.html` is ~22 MB instead of ~63 MB), the realistic-metropolis map pass
(`generate_realistic_city.py`: asymmetric downtown/frontage blocks, beltway gateways with
ramp interchanges, distinct suburbs/industrial port/airport/road circuit, coastal villages,
farms/woodland/lake, land- and connectivity-checked roads/floors; shipped
`large_city.json`/`large_city_preview.png` regenerated), the title-screen per-knob performance
overrides (every profile setting editable on top of a preset, persisted alongside the
profile), the road axis-lock, outward road shoulder (doubled edge-paint-to-sidewalk band),
sidewalk elevation, low-poly palm trunk cylinders, the palm-palette ground-foliage
understory (deterministic batched fern/shrub/grass clumps around palms and roadside
furniture, no 2D collision), low-poly streetlight poles (rectangular
plinth + six-facet tapered shaft under the original flat sl-3 cobra-head art; the shipped stack drops
the redundant sl-2 arm stamps), the wooden utility pole (sixteen up-1 post stamps collapsed
into a low-poly timber post plus a real vertex-coloured crossarm mesh: beam, four
insulators and transformer can, placed along sidewalked roads, strung with three overhead
wires to each pole's two closest neighbouring poles, and flattened like the
streetlights), REDNECK pedestrian, pedestrian keep-right (plus the per-walker right-half
`_lane` offset so same-direction walkers spread instead of single-filing the strip center),
pedestrian head look-at (scored POI attention over buildings / empty slabs / cars / wrecks /
off-road cars), car paint
cloud-reflection (plus the parked/real car brightness match: the traffic paint's
`PAINT_LIFT` and the mipmapped car lamp layer), streetlight glow, street-network streetlight placement, building-height-scale,
prop-only rebuild, directional edge-light (sun-shadow + headlight/streetlight, actor and
stacked-prop-slice) passes, the
map-load acceleration pass (shared road segment index + paint-mask chunk grid + indexed
junction/median projections), the slow planned junction-turn arcs (approach braking +
Bezier corner sweep + stop-for-obstacle), the driven-car steering-velocity model
(yaw inertia + finite tire grip → drift/spin-out), the physics-driven evasive
traffic swerve (driven-car handoff, off-lane escape band, pure-pursuit re-rail, and the
T-bone speed-up escape that accelerates the threatened car out of a crossing hit), the bottom-left HUD minimap, the world-space waypoint guide arrow, the `/`
runtime console (`set_time` day/night presets), the windowed `fps_bench.gd`
FPS benchmark, the palm-sway/minimap frame-rate pass (bucketed, view-limited
sway at 12 Hz; 20 Hz minimap redraw with cached outline bounds), and the
GDScript hot-loop pass (direct packed-array appends in the mesh builders,
hoisted paint-mask lookups, cached traffic fleet + hitbox for the car gap/
swerve scans), and the second map-load pass (finer crossing-pair grid, AABB-culled
road projections, true-distance paint-chunk skips with inside early-out, a
single-bounds-pass mask candidate list, pedestrian junction prefilter, traffic
reusing the city road frame, the sidewalk finish pass (rough-specular concrete
plus recessed, AO-darkened expansion joints), a profiler that loads exactly
one map, and the map-editor preview/overlay frame-rate pass (viewport-culled
overlay, capped road-ghost samples, cached road centerlines for hover queries),
and the title-screen loading pass (main.tscn built under the root while the
title stays up with a staged `City3D.build_progress` bar, hand-over only on
`game_ready`), the rounded sidewalk corner returns (raised corner pours on
the asphalt fillet curb radius, with trimmed strips, seam overlaps and brick-red
tactile dome bands at every zebra curb ramp and around the rounded corner
returns), and the inset sidewalk curb
lines (offset inner outlines along the road-facing slab edge, continued
around the rounded corner returns and gapped with the sidewalk rows), and the
1x world-scale revert (`CityLayout.MAP_SCALE` back to 1.0, island bake back to
4.0; shipped maps and dev-tour spots scaled back up with `scale_map.py`), and the
2x island-shape enlargement (`island_shape.gd` bake `MAP_SCALE` 4.0 → 8.0, doubling the
landmass ~288k → ~576k px wide; the city content keeps its authored 1x scale and now
sits inside the larger island), and the
junction-skinning pass (row-mask AABB test that keeps raised sidewalks off skewed
crossing corridors, floor slabs clipped to the road corridors, shallower tactile bands
that follow the rounded curb return, narrower MUTCD zebra bars, and MUTCD lane-dash /
double-yellow proportions with a 1.2 m stop-bar setback), and the T-junction sidewalk
seal (crossing corridors use flat ribbon ends for the sidewalk row mask, so a stub
that stops just past the centerline no longer erases the through road's far sidewalk),
and the frame-rate pass (per-cell prop MultiMesh batching with tight frustum AABBs,
2048 directional shadow atlas, throttled/de-duplicated lighting + rim uniforms, cached
car day factor and headlight writes, cached-fleet junction scans and staggered swerve
ticks, and the `_perf_probe.tscn` render bisect), and the **low-end / Chromebook pass**
(`quality.gd` presets with `--quality` + auto-detection, 0.6x internal render scale via
content-scale VIEWPORT, `detail_level` shader LOD in the asphalt/sidewalk/crosswalk/grass/
sand/water shaders, prop+actor rim pass and prop shadows and palm sway off, smaller
streetlight ceilings/car-headlight/fleet/minimap budgets, 30 Hz physics, vertex-coloured solid
batching so tower/floor tints stop costing a draw call each, an opt-in world-cell split for
the static batches (`--static-cell`, measured slower than one merged mesh per material and
therefore off by default), the `lowend_bench.tscn` hardware simulator, and the
F/CAR auto-run car entry (nearest enterable car inside 40% of the view radius, nearest
door side, `test_move` steering around obstacles, board on arrival), and the all-visible
streetlight pool (selection driven by the player's live render distance instead of a fixed
nearest-16 hand-off, with the Compatibility light limits raised to 64 per object and 80
renderable), and the resolution-independent camera framing (the `player.gd` zoom targets are
scaled by the live content height so a bigger window or the LOW render scale frames the same
slice of the city), and the pause menu (Esc / window-focus-loss overlay that freezes the
game, blurs the live frame with a clear-to-blur animation, and shows a pan/zoom city map with
A* waypoint routing — the closest reachable street access — mirrored as a yellow route on the
HUD minimap plus a gold guide arrow ahead of the player/car; the pause screen restyle puts the `von_city_logo_horizontal.svg` lockup on the
left with a right-aligned `PAUSE`, switches the old Pricedown face to the Rubik variable font,
darkens the backdrop and greens the pause-map palette), and the scene-FX pass (bullet
tracers/trails/impacts and crash bursts are flat quads + CPU particles under `City3D`, not
a 2D overlay, so towers occlude them and the real sun/moon/shadow/street-light passes shade
them), the building-proximity pedestrian spawn weighting (sidewalk spawn spots beside
buildings draw many more recycled walkers than empty blocks, park and coast), the
sample-based driven-car engine audio (six CC0 recorded RPM loops equal-power crossfaded
by road speed and pedal load), and the event-based car crash-impact audio (four material
responses × four severity layers × three seeded variants, equal-power crossfaded by closing
speed, fired from the shared `_crash_fx` hook with contact panning, distance gating and no
imported crash recordings), and the crosswalk-yield traffic braking (walkers hand traffic a
fixed curb-to-curb crossing segment, cars brake at the painted stop bar, turning arcs pause
for a walker), and the pedestrian-attention pass (walkers gaze at the live player, lock a
stare on them while a weapon is out, and panic-run or freeze-and-look when a pistol/AK shot
is heard nearby or passes close), and the map/junction eyesore-repair pass (terminal/asphalt and
roadside-sign placement fixes, tangential racetrack pit merges, and junction concrete cleanup),
and the streetlight/sign knockout pass (a car at ≥1400 px/s flattens a
streetlight or an upright panel sign: the prop retires its 2D footprint, City3D
hides that prop's batched instances and drops a fallen pole / face-up sign with a
short topple tween — signs also retire their layer-1 panel collider — and the
night pool stops seating a flattened lamp), and the avenue-median collision removal
(raised medians keep their 3D island but no longer build a 2D `MedianWalls` body, so the
player, cars and bullets pass over them), and the streetlight edge-fade fix (lamp selection
now reaches the render distance plus each lamp's own omni range and a drive-speed travel
pad, and a newly seated lamp turns on at the live night level while still fully off screen,
so pools no longer brighten in from the edge of the view; the LOW/MEDIUM streetlight
ceilings were raised to cover the larger in-view set), and the pedestrian bravery/health pass
(each walker rolls LOW/MED/HIGH nerve per spawn: LOW always flees, MED flees from gunfire but
brawls when punched, HIGH answers gunfire with hostile pistol bullets or fists and fights
until death or the player escapes, and drops one bravery point below 30 % health except for
HIGH; walkers now have HP, are hit by player punches and every player bullet, and disappear
when killed), and the panic corner-crossing (a fleeing LOW/MED walker that reaches a junction
crosses that side street on its zebra and keeps running along the same road instead of holding
the curb; only a road end or an unsignalized corner with no side-street zebra still holds), and
the brick-red tactile
band pass (the yellow dome pads kept their truncated-dome relief but took the reference
photo's dusty brick-red colour, and a landing that reaches a rounded curb return is now
poured as a dome band on the fillet circle — one shared arc length per angle keeps the
domes round across the curve (per-vertex radius sheared them into ellipses) — so corners
read like the reference's curved corner paving), and the web-export size pass (dev screenshot/map
artifact folders carry `.gdignore` and the Web preset excludes `*.png` plus the
Detroit/OSM/audit JSON, taking the single-file `von-city.html` from ~476 MB to ~63 MB), the
single-file web-compression pass (the builder now gzip-compresses the exported WASM/PCK and
decompresses them in the browser with the native `DecompressionStream`, taking the inline
`von-city.html` from ~63 MB to ~22 MB; the Web preset also drops the unused Highway Gothic /
Pricedown fonts, the legacy prop billboard shader and the dev-only probe/tour/bench scenes),
and the
always-top-down camera (the 55° TEMP 3D orbit slider is retired and the later driving
tilt/yaw is gone too; the gameplay camera sits straight down and north-up on foot, in a car
and in the map editor, mouse aim un-projects through the 3D camera in
`City3D.screen_aim_vector()`, and the runtime map editor shares the same top-down view), and
the developer inspect mode (`dev_mode on|off` hovers walkers/traffic cars in the
top-right panel and copies the readout with Ctrl+C; read-only for actors), and the
building-texture dev pass
(`dev_inspect.gd` also picks the hovered building; a left click exports a color-coded,
UV-unwrapped `base.svg` + `layout.json` under `user://building_textures/<id>/`, attaches it
to the building and re-skins just that tower — a painted `albedo.*` in the same folder is
picked up by the next click, `X` clears the texture and Ctrl+click re-exports the sheet), and
the player HP bar + death overlay
(top-right `#823535`/`#35824e` HP bar fed by `hp_changed`, and a full-screen `died` overlay
with a random canned sign-off and PLAY AGAIN/Enter respawning at the spawn point), and the
blood-splatter pass (`blood_fx.gd`: every player/pedestrian damage tick sprays directional
dark droplets and lays flat splatter quads at the actor's feet, which hold for 22 s then fade
slowly and free themselves; capped by a `blood_fx` group budget, plus a quick red
`ActorMirror3D.hurt_flash()` silhouette tint on the same hit), and the procedural
background-wind bed (`wind_ambience.gd`: a seamlessly looping, gusting stereo noise loop
synthesized in staged chunks at boot, paused with the rest of the audio), and the
pedestrian car-dodge reflex (`pedestrian.gd` `STATE_DODGE` + `pedestrians.gd`'s
`threat_cars` feed: a walker whose body/head FOV sees a fast car on collision course dashes
off its predicted path and walks back to the nearest sidewalk), and the parallel-parking
pass (a deterministic share of urban generator roads, plus a per-road editor switch that
adds width automatically, carry a `parking` bay on each curb while the travel carriageway
keeps its authored width; `road_asphalt.gdshader` lays lane paint/tire wear inside that
carriageway, `traffic.gd` lane centres and swerve bounds do the same, and dense nose-to-tail
curb slots with occasional 1-3-car gaps spawn batched parked-car body/lamp quads under
`City3D` plus one 2D `StaticBody2D` blocker each, clear of junction boxes and zebras, and a
hit retires that blocker/quad and hands the car to a `RigidBody2D` (`parked_car.gd`) that
slides, spins and collides under friction), and the sidewalk-corner connection fix (the
raised corner patch now extends along each host strip past the bite's own reach by half
the strip width plus one sample step (on top of the 90 px margin), so a trimmed sidewalk
row can no longer leave a grass notch between the straight strip and the bulb; the tactile corner band also requires the
poured concrete to back the full pad depth and is dropped entirely when the bulb was
mostly clipped by a live lane). The shoreline is now the replacement
`new_island_shape.svg` (also at `assets/island_shape.svg`): `bake_island_shape.py` bakes
its six closed subpaths into `island_shape.gd` (main island first, matching the old
72,000-base-px frame), and City/City3D/minimaps/editor now draw, clip and walk every
landmass instead of assuming a single ring. The weapon switcher/wheel pass adds
`weapon_hud.gd` (tap Q cycles with a bottom-centre wide black icon+name bar styled
after the reference: white silhouette icon, white Archivo name, soft horizontal blur sides;
hold Q opens a
blurred 0.25x-speed radial wheel with pointer/WASD sector picking, and restores
`Engine.time_scale` on every close/cancel path), the supplied white silhouette icons under
`assets/weapons/weapon_icons/`, the Archivo variable face, and a `weapon_changed` /
`set_weapon()` selection path in `player.gd`.
Also cleaned the working tree of test-run remainders: probe/variation/crack captures, the
tour/road comparison folders, `*.bak` map backups, the Overpass tile cache and unreferenced
test videos were removed, and the corresponding patterns now live in `.gitignore`.
The placeable-dynamite pass adds `dynamite.gd` (`PlacedDynamite`: 4 s fuse, proximity blast,
persistent ash) with `player.gd _place_dynamite()` and `pedestrian.gd receive_blast()`.
The Extreme grass pass gives `grass.gdshader` a photographic layered-turf path (olive/straw
patchwork, fibrous undergrowth, two scales of antialiased tapered blades and height-derived
normals, plus a third coarser, low-contrast blade lattice that carries a faint 3D blade grain
out to the driving/map-editor zooms once the close lattices are sub-pixel, with the broad
patch fields on gradient noise so they stay organic once the blades fade at wide zoom) while
LOW-HIGH retain the original lawn. The Extreme sidewalk pass gives `sidewalk.gdshader`
a cracked, worn photorealistic pour (gradient-noise patchwork plus staining, per-slab
tone with a polished mid-span wear lift, warped cell-border hairline cracks plus fine
crazing, pits, leaf-litter flecks, spalled joints and a height-derived normal). The Extreme
road pass gives `road_asphalt.gdshader` a rougher reference pour (gradient-noise patchwork,
stronger tonal break-up, dense exposed aggregate with pits, darker tar-sealed cracks with
relief, harder-worn paint and a height-derived normal) while LOW-HIGH keep the original finish. The
parked-car deformation pass gives loose/frozen parked cars the traffic-car dent system (crash dents with collider
footprints plus squash/crumple, bullet dimples, shove/blast dents; bullet hits on still-parked slots swap in a frozen
dented body via `dent_parked_car`, and the freeing hit dents the spawned slider via a pending dent in `knock_parked_car`).
The parked-car hijack pass adds `hijack_minigame.gd` (3-stage timing-bar lockpick on F/CAR next to a curb-parked car: `City.steal_parked_car` + `Traffic.spawn_stolen_car` steal the slot into a claimed car on success).
The road-render repair pass fixes the parking-lane paint offset (`_ribbon` now masks at `hw - parking`), unconditional curb-skirt tests near junctions, zero-shoulder helper fillets, lifted continuation patches, narrow-lane corner radii, cleaned-centerline mask corridors, junction-disc floor clipping, capped utility spans with single-wire armless stacks, surface-aware fallen poles/signs on decks, narrow-median paint guard, across-aware manual-zebra parking clearance, and headless-lamp suppression.
The v4 map validation gate ran `DEFAULT_MAP_VERSION` 14 → 15 and shipped the seed-27
candidate (`new_city.json` → `large_city.json`: 218 roads / 1061 buildings / 578 floors /
3823 props with VON FAIR, STARLITE DRIVE-IN, SEAVIEW RESORT, prison and outlets POIs):
round 1 was CONDITIONAL FAIL (two shoreline roads + two boardwalk slabs + ten on-asphalt
props and a 70-sign DNE ring, filed back in `swarm/build_V_validation.md`); the four
generator fixes re-gated to a PASS (island 0, props-on-roads 0, MUTCD 0 FAIL / 14 WARN,
1-component graph 24/24) and the swap shipped.
Update this line whenever the file is re-verified._

## What this game is

**Von City** is a top-down, open-city action sandbox prototype built with **Godot 4.7.2**
(GDScript, GL Compatibility renderer, Jolt Physics). It is a GTA-style playground: roam a
large procedurally generated island metropolis on foot or in traffic cars, fight with fists
and guns, and edit the city live while playing.

Key characteristics:

- **2D gameplay, 3D presentation.** Player, collision, traffic and HUD are 2D; the city,
  buildings, props, water and shadows are real 3D meshes. A perspective `Camera3D` sits
  straight down and north-up on foot and in a car alike, so 1 world unit in 2D equals 1 unit
  in 3D (2D `(x, y)` → 3D `(x, z)`, height is 3D `y`) and the views stay aligned. See
  `city_3d.gd` and `actor_3d.gd`.
- **Hands-on sandbox.** Walk/sprint, aim with the mouse, punch, and use pistol / AK-47 /
  dynamite. Cars drive a procedural traffic system; you can enter a slow car and drive it.
  Many urban streets have a parallel-parking bay on each curb with dense parked cars (solid
  obstacles to the player, traffic and bullets); roads without bays stay narrow. REDNECK pedestrians walk both sidewalks
  (one-way per strip, keeping right) and cross at
  the zebra crossings.
- **Large single island.** An imported island outline (`island_shape.svg`) with beaches,
  coastal water, a compact downtown, beltway interchange gateways, older suburbs,
  industrial port, regional airport, road circuit, coastal villages and large rural belts.
- **Day/night cycle** (default 20 real minutes per in-game day), real sun/moon shadows,
  genuine car headlights and warm streetlight pools at night. Actor sprites add a stylized
  inner edge light on the side facing the current key light (warm at noon, orange at dusk,
  cool blue under moonlight), suppressed while the actor stands in a building shadow and
  warm-tinted by nearby headlights or street lamps.
- **Built-in runtime map editor** for roads (curved/spline with lanes, medians, sidewalks,
  crosswalks), buildings, floor slabs and slice-stacked props. Maps save to `user://`.
- **Multiple targets.** Export presets exist for Windows, Android and web; the web build can
  be packaged into one self-contained HTML file.
- **Scratch lineage.** Several systems are ports of Scratch projects (`Actors.sprite3`,
  `ObjectEditor.sprite3`, the `assets/objects/*.txt` slice lists). Comments frequently cite
  the original Scratch behavior; preserve that context when editing.

## Quick start

| Goal | Command / action |
| --- | --- |
| Open in editor | Open `project.godot` with Godot **4.7.2** (bundled: `Godot_v4.7.2-stable_win64.exe`). |
| Play from editor | Run the project; `title_screen.tscn` is the main scene. Press **Start**; the title stays up with a loading bar until the city build completes, then `main.tscn` becomes the scene. |
| Play from CLI | `Godot_v4.7.2-stable_win64.exe --path .` |
| Play prebuilt Windows build | `Von City [Prototype].exe` (may not exist in a fresh clone; it is gitignored). |
| Build single-file web game | `build-von-city-html.bat` → writes `von-city.html` (requires Python 3; see below). |
| Profile map load headless | `Godot_v4.7.2-stable_win64.exe --headless --path . --script res://profile_load.gd -- res://large_city.json` (defaults to `detroit_downtown.json`; the trailing path overrides it) |
| Benchmark FPS (windowed) | `Godot_v4.7.2-stable_win64.exe --path . res://fps_bench.tscn` (add `-- --night` for the lit pass; see `fps_bench.gd`) |
| Benchmark a weak Chromebook-class device | `Godot_v4.7.2-stable_win64.exe --path . res://lowend_bench.tscn` (1366x768, auto/low preset, CPU+GPU cost split, memory gate, `-- --simulate` to feel the pacing; see `lowend_bench.gd`) |
| Force a quality preset | Append `-- --quality low\|medium\|high\|extreme` to any run (a pure preset: saved custom tweaks are ignored for that run). In the normal game the profile is chosen on the title screen (**Settings** → Auto / Low / Medium / High / Extreme) and saved to `user://von_city_settings.cfg`; the same panel exposes every profile knob (render resolution, shader detail, shadows, shadow map size, prop shadows, edge light, palm sway, traffic/pedestrian density, streetlight and car-headlight budgets, water detail, minimap/rim refresh, physics rate) as an override of the selected profile, also saved there. Auto-detection (Web export / weak Intel-Mali-Adreno GPU / ≤2 cores / <5 GB RAM → LOW; ≤4 cores or <9 GB → MEDIUM; otherwise HIGH; never Extreme — it is opt-in only) only runs for **Auto**. |
| Traffic sanity probe | `Godot_v4.7.2-stable_win64.exe --headless --path . --script res://traffic_probe.gd` |
| Pause-map A* probe | `Godot_v4.7.2-stable_win64.exe --headless --path . --script res://road_path_probe.gd` (add `-- res://detroit_downtown.json` for Detroit) |

Python helpers require Python 3; `preview_large_city.py` additionally needs Pillow.
The `.bat` build script looks for `Godot_v4.7.2-stable_win64.exe` next to itself, then
`GODOT_EXE`, then `godot` on `PATH`.

## Controls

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
| `F` | Enter/exit a car. Alongside a slow car it boards immediately; otherwise it auto-runs to the nearest enterable car within 40% of the view radius (toward its nearest side, steering around walls/props/cars) and boards on arrival. Pressing `F` again cancels the run. Next to a curb-parked car it opens the hijack minigame instead: hit the action (left click / `Space` / `F` / gamepad `A` / touch tap) while the needle is in the green, three stages to steal it; three misses locks it for a few seconds, `Esc` cancels. |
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

Map editor (while active): `1` Road, `2` Building, `3` Floor, `4` Prop, `5` Eraser;
`F5` save, `F9` load, `F` fit map, `G` grid snap, `T` sharp road corners, `Z` (hold) axis-locks
the next road segment to horizontal/vertical, `R` rotate prop, right mouse cancels, middle
mouse or `WASD` pans, wheel zooms. Full details are in the header comment of `map_editor.gd`.

## Where everything lives

All paths are relative to the repository root.

### Entry points and wiring

| Path | What it does |
| --- | --- |
| `project.godot` | Project settings: name, main scene, physics (Jolt), renderer (GL Compatibility), icon. The `fire` input action is defined but scripts read keys directly. |
| `title_screen.tscn` / `title_screen.gd` | Lightweight boot scene (the project's main scene): splash, title logo, music credit, and a **Settings** button that opens the performance panel. The panel lists the Auto / Low / Medium / High / Extreme presets and generates one row per `QualitySettings.KNOBS` entry (render resolution, shader detail, sun/prop shadows + atlas size, actor/prop edge light, palm sway, traffic/pedestrian density, streetlight/headlight budgets, water detail, minimap/rim refresh, physics rate) so any knob can be overridden; edited rows turn amber, and **Reset to profile** (or picking a preset) returns to the preset defaults. The choice and overrides are saved to `user://von_city_settings.cfg`. Press **Start** to load `main.tscn`. The title always renders at native scale (the profile's reduced render scale would blur the menu) and hands the scale over on Start. The game scene is instantiated under the tree root but **the title screen stays up** (its UI lives in a high `CanvasLayer`) with a progress bar fed by `main.build_progress`; the scene is only adopted as `current_scene` on `main.game_ready`, once the city, traffic and pedestrians have finished their first build. This is what keeps the sky void hidden. |
| `main.tscn` / `main.gd` | The game: spawns `Player`, `MobileControls`, `MapEditor`, `Console`, the bottom-left `Minimap`, the world-space `RouteGuide` waypoint arrow, the top-right `PlayerHud` HP bar, the bottom-centre `WeaponHud` switcher/wheel, the `HijackMinigame` lockpick bar and the `DeathScreen` overlay; the scene also holds `City`, `City3D`, `Traffic` and `Pedestrians`; owns the crosshair and HUD. Camera follow (the 2D look-ahead here, the top-down `Camera3D` in `city_3d.gd`) lives in `player.gd`; the crosshair hides while driving, hijacking and after death. Owns the loading hand-off (`build_progress` forwarded from `City3D`, `game_ready` after traffic/pedestrians first build), parks `player.input_enabled` plus map-editor/console/touch/weapon-wheel/hijack `_input` until ready when booted behind the title screen (`loading_gate` meta), and does the same parking on `Player.died` so only the death overlay owns input (a death also cancels any hijack).
| `player.gd` | Player character (`CharacterBody2D`): movement, aim, punches (the fist tween also runs a melee scan that calls pedestrian `receive_punch`; holding LMB unarmed raises the left fist in front of the face via `is_blocking()`, and `receive_punch()` blocks NPC punches outright while bullets/cars ignore the guard), weapons, HP, car entry/exit (including the F/CAR auto-run to a nearby car's door side, plus the curb-parked hijack: hugging a static slot opens the lockpick minigame via `start_parked_hijack()`, far slots get the same door-side auto-run, and success steals the slot into a claimed `TrafficCar` through `finish_parked_hijack()`), camera, engine audio, keyboard/mouse/gamepad/touch input, screen shake. While `_hijack_active` the player stands still at the door and movement/fire/enter input is parked (losing `input_enabled` to the editor/console/death aborts the attempt). Weapon selection goes through `set_weapon()`, which emits `weapon_changed` exactly once per real change for the HUD; `set_weapon_wheel_open()` parks mouse aim, fire and number-key switching while the hold-Q wheel is up. `harm()` decrements `my_hp` and emits `hp_changed`; reaching 0 latches `is_dead`, exits a ridden car, zeroes movement, teleports the body to `spawn_point` (captured in `_ready`) and emits `died`. `receive_car_crash()` makes the ridden car's crash/bullet damage hurt the driver (1-3 HP scaled by impact, on its own short cooldown; see the crash-damage rule). `respawn()` restores HP/input at that spawn point and emits `respawned` (PLAY AGAIN), without reloading the scene. The dead branch of `_physics_process` parks control but keeps camera/render ticking. A damage-only `Hurtbox` Area2D (radius 40, layer 1) rides the body so NPC bullets land on a generous target while movement/collision keep the tight 15px `Collision` capsule; `_ready()` tags it with a `damage_target` meta and `enter_car`/`_restore_player_body` toggle its collision layer. |
| `player_hud.gd` | Top-right HP bar (`Control` in the `HUD` CanvasLayer, added before the console/dev panel). Binds to `Player.hp_changed` and draws only the `#823535` track with the eased `#35824e` fill — no caption, number or backing plate. Read-only; no input. |
| `weapon_hud.gd` | Weapon switcher flash + hold-Q radial wheel (`Control` in the `HUD` CanvasLayer, above the HP bar and below the console/dev/pause overlays). Binds to `Player.weapon_changed`: every real switch fades in a bottom-centre wide black bar matching the reference — sharp black rectangle sized to ~17% of screen height, white silhouette icon (`assets/weapons/weapon_icons/`, imported at `svg/scale=8.0` with mipmaps), black side gradients that are fully opaque at the bar edge and fade to transparent outward, and the weapon name in white Archivo (`assets/fonts/Archivo-Variable.ttf`, semibold `FontVariation`). Tap Q (< `HOLD_DELAY` 0.22 s) cycles through fists → pistol → AK-47 → dynamite; holding Q opens a four-slot wheel over a `pause_blur.gdshader` backdrop and sets `Engine.time_scale` to 0.25 until release (restored on cancel, pause/death/editor takeover and tree exit, with a muffling Master-bus lowpass while slow motion lasts). The pointer direction, or WASD/arrows/right stick while the mouse is still, picks the sector; the centre shows the aspect-fit highlighted icon, name and ammo line; release selects via `Player.set_weapon()`. Q is ignored while the console, map editor, a text field, the loading gate, pause/death overlays, a hijack minigame or a car owns input. Wheel/flash timers use wall-clock time so slow motion does not stretch them. |
| `hijack_minigame.gd` | Parked-car lockpick minigame (`Control` in the `HUD` CanvasLayer, same layer as the weapon wheel). Opens when `Player.start_parked_hijack()` parks the player at a curb slot; runs a 3-stage ping-pong timing bar (needle vs green zone, per-stage speed/width) with a 3-strike fail rule, then steals the slot (`City.steal_parked_car` → `Traffic.spawn_stolen_car` → `Player.enter_car`) or locks it for `FAIL_COOLDOWN`. Action is left click / `Space` / `F` / `E` / gamepad `A` / touch tap, `Esc` cancels; losing gameplay input (editor/console/death/pause) aborts via the player's hijack flag, and dev-inspect clicks treat it as input-owning. |
| `death_screen.gd` | Full-screen death overlay (`Control` in the `HUD` CanvasLayer, added after the pause menu so it draws above every HUD layer). Binds to `Player.died`, picks one of twelve canned lines (`It's over!`, `That's a wrap!`, `And cut!`, `Finished!`, `End of the road!`, `That's all she wrote!`, `Time's up!`, `Dead end!`, `Show's over!`, `Better luck next time!`, `"Our time has passed, Miguel."`, `YOU DIED`), fades in the dim backdrop + centered phrase and offers **PLAY AGAIN** (`Enter`/`Space` too). That calls `Player.respawn()` (fresh HP at the spawn point, no city reload); Main re-enables the tools it parked on death. It does not pause the tree: traffic keeps running behind it while the player stays parked. |
| `player.tscn` | Player scene tree; its `Sprite2D` children are mirrored into 3D. |

### City world

| Path | What it does |
| --- | --- |
| `city.gd` | **Authoritative city data + 2D collision.** Holds roads, buildings, floors, props and crosswalks; serializes to/from JSON; owns junction math, auto-crosswalks, raised-median run splitting (`get_median_runs`), the per-road `parking` bay width + procedural parked-car slot list, save/load, and spawns invisible `StaticBody2D` footprints for buildings, props and parked cars (medians are visual only, no collision). It draws nothing. Emits `map_changed` for street/layout edits and the narrow `props_changed` for prop-only edits (see architecture rules). `get_road_frame()` builds the shared polylines/junctions/zebras/medians once per layout change and reuses one `build_segment_index()` (per-segment point grid + finer crossing grid + cached cumulative arclength) for junction search, arm counts and crosswalk incidence — keep junction/crosswalk queries on that index instead of walking whole-road AABBs. `get_parking_spots()` lazily derives deterministic curb slots from that frame (along-road junction cut + zebra clearance, dense nose-to-tail runs with hashed 1-3-car gaps, tint and orientation) and rebuilds the 2D blockers; `city_3d.gd` renders the same list. `add_road()`/`set_road_parking()`/`apply_road_style()` treat the editor's parking switch as a bay width and add/remove `2 * parking` from the authored travel width automatically. `knock_parked_car()` converts one slot on impact: it emits `parked_car_knocked`, retires the static blocker and deferred-spawns a `parked_car.gd` `RigidBody2D` with the hit velocity/spin (the freeing hit's speed and striker footprint are carried as a pending dent so the new body crumples too, and a bullet-dented frozen visual in the slot is reused with its damage); `get_parked_knocked()` lets City3D re-hide those slots after a rebuild. `steal_parked_car()` is the hijack path: same hide/blocker retire as a knock but returns the slot so traffic can spawn a claimed car there, with `get_nearest_parked_spot()` / `parked_can_enter_from()` / `parked_enter_side_point()` as the F/CAR scan, hug test and door stance. `dent_parked_car()` answers bullet hits on still-parked slots the batched quads cannot show: it swaps the slot to a frozen deformable body at the same pose (hidden batch via the `parked_car_hidden` signal, slot stays solid and un-knocked), capped by `MAX_DENTED_PARKED`; `mark_parked_loose()` marks the slot knocked once that body first slides. The frame deliberately does **not** retain that segment grid (it is tens of MB on Detroit); the pause-map road graph builds its own index for its one-time graph pass and drops it. Buildings may carry an optional `texture` folder (dev-mode wall texture; `set_building_texture()`/`get_building_texture()` round-trip it through `to_dict()`/`from_dict()` without emitting `map_changed`), and `building_at()` AABB-prefilters custom outlines (its `pos` is the centroid, not the bbox centre) before the exact polygon hit test. |
| `city_3d.gd` | **All city visuals.** Builds road ribbons, junction fillets (plus the raised sidewalk corner pours on the same curb radius, the brick-red tactile dome bands at zebra landings and around the rounded corner returns, and the inset curb line both straight and around the corner returns), paint, sidewalks, curbs, raised median islands, buildings, floor slabs (clipped to the road corridors), props (including low-poly palm trunks, streetlight poles and timber utility posts with real vertex-coloured crossarms, plus the decorative palm-palette ground foliage scattered on grass around palms and roadside furniture), the **batched parked cars** (`_build_parked_cars`: one MultiMesh per body tint plus one lamp/glass MultiMesh, so a knocked car can hide just its own instances), beach/water/grass, sun and sky, the follow `Camera3D` (always straight down and north-up, on foot, in a car and in the map editor), and the day/night cycle. Buildings live in their own **`Towers`** node/batch (separate from `Streets`) so `refresh_towers()` can re-skin after a dev-mode texture export without re-running the road/floors pass; a building with a `texture` folder is built as its own `StandardMaterial3D` mesh (`_textured_wall` / `_textured_flat_poly`, concrete parapet, AC unit, per-building concave collider), everything else keeps the batched vertex-coloured box. Also owns the night streetlight pool (real `OmniLight3D`s seated on every cobra head inside the render distance) and the sl-3 lens emission. Median islands are visual only (no 2D collision) and share `CityLayout.get_median_runs()` with any other derived geometry. Listens to `City.map_changed` and rebuilds; `City.props_changed` triggers a cheap props-only rebuild that keeps streets/towers/ground intact. The first build is **staged across frames** (`_build_pump()` yields every `BUILD_FRAME_BUDGET_MS` inside the ribbon/fillet/sidewalk/median/crosswalk/ramp loops) and reports `build_progress(ratio, label)` / `build_finished`; the title screen drives its loading bar from those signals. Paint-mask scans run through `_build_paint_chunks()`'s per-road chunk AABB grid (see architecture rules) rather than a linear scan of every segment. |
| `building.gd` | Invisible 2D collision footprint for a building (rect or polygon). Visual box comes from `city_3d.gd`. |
| `prop.gd` | Invisible 2D collision footprint for props (palm, avenue lamp, streetlight, utility pole, signs). Visual slice stack (plus the palm trunk cylinder, streetlight pole/plinth and utility post/crossarm) comes from `city_3d.gd`. |
| `island_shape.gd` | Island shoreline rings baked from `assets/island_shape.svg` by `bake_island_shape.py` (`MAP_SCALE = 8.0`). `polygons()` returns every landmass (main island first; the main ring's bbox is ~576,000 world px wide); `polygon()` returns just the main ring for one-outline callers. Used to clip city content and draw land/water. |
| `road_asphalt.gdshader` | Road surface, lane lines, paint masks, the per-lane polished tire-wear stripes (faded at junctions via the `COLOR.g` mask, and cleared with the centerline in the median band of divided avenues), the subtle rough-specular sheen on the bare aggregate, the rough-specular paint sheen on white markings, the near-mirror double-yellow centre line that throws a hard bright streak under car headlights, and the aged-pavement tar-sealed crack pass: a world-space warped cell-border network plus a patchy fine alligator level set, drawn after the paint so tar crosses markings. Cracks are world-anchored (no UV2) so they continue across ribbons, fillets and crosswalk underlays. Marking dimensions follow MUTCD proportions: `LANE_DASH_PERIOD` is a 10 ft stroke / 30 ft gap (25% duty, 1560 px at 1x), the double yellow is two ~4 in beads 28 px apart, and zebra bars are `CROSSWALK_BAR` = 240 px on a crossing that paints 3 broad bars on ordinary streets and 4 on the widest avenues (`ZEBRA_MIN_BARS`/`ZEBRA_MAX_BARS`). The `parking_w` uniform pulls the whole painted carriageway (edge lines, lane dividers, tire-wear tracks) inside the curb parking bays so the bay itself stays bare asphalt. At `detail_level` 3 (Extreme) it switches to the rougher reference pour (gradient-noise patchwork, stronger tonal break-up, dense exposed aggregate with footprint-faded pits, darker tar snakes at 55% opacity with relief, harder-worn paint, height-derived normal); LOW-HIGH keep the faint 15% tar stain and the original finish. |
| `palm_trunk.gdshader` | Bark for the low-poly palm trunk cylinders and timber utility posts. `city_3d.gd._wood_palette()` samples the real `pt-1a` / `up-1` slice into dark/mid/light tones and feeds them as uniforms; this pass scatters them with two octaves of world-space value noise (world space because the post instance is a non-uniformly scaled unit mesh, so UV/triplanar projections would smear vertically). |
| `prop_billboard.gdshader` | **Unused legacy.** Camera-facing billboards for the old `pt-1` / `pt-1a` palm trunk slices. Palm trunks are now real low-poly cylinders built by `city_3d.gd` (`_trunk_cylinder_mesh` / `_flush_prop_trunks`), so nothing preloads this shader. Keep only as a reference for the old billboard math. |
| `sidewalk.gdshader`, `floor_pavers.gdshader`, `crosswalk.gdshader`, `tactile_paving.gdshader`, `grass.gdshader`, `sand.gdshader`, `water.gdshader`, `shore_blend.gdshader` | Ground/water/shore materials used by `city_3d.gd`. `floor_pavers.gdshader` is the block-slab variant of the sidewalk pour (same grain/stain/crack/sheen/`detail_level` stack plus running-bond paver courses with recessed mortar joints; per-slab tint via vertex COLOR). `grass.gdshader` keeps the original inexpensive lawn on LOW-HIGH; at `detail_level` 3 (Extreme) it builds a photographic turf from olive/straw macro patches, warped anisotropic fibre, and two world-space lattices of tapered antialiased blades whose roots are dark, tips catch the key light and whose height gradient becomes a world-space `NORMAL` via screen derivatives. `BLADES_PER_CELL` (4) puts four hash-jittered blades in every lattice cell, so the Extreme field carries 4x the blades of the original one-per-cell pass at 4x the per-pixel blade cost (Extreme only). A third, coarser lattice (84 px cells, low contrast) carries a faint blade grain out to the driving/map-editor zooms: it fades in around a pixel footprint of 6.5–9 and out past 36–58, is skipped entirely below a footprint of 6.5 (on foot the zoom never reaches it) so it costs nothing in the common close gameplay view, and its blades are smoothed by a footprint-wide AA filter so they dissolve into soft strokes instead of a crawling speckle field. `grass_blades` takes that pixel footprint as an argument (screen derivatives are undefined inside the branch) and `aa` scales with it. The broad macro/clump/pile/straw fields use gradient (Perlin) noise (`gnoise`/`gfbm2`: quintic fade, two rotated octaves, a gain that restores the value-noise spread) instead of the value noise the cheap lawn uses, because bilinear value-noise cells read as axis-aligned squares once the blades fade out at driving/editor zoom; the fine fibre grain additionally fades to its mean by pixel footprint. Blades fade back into the fibrous mat at map-editor zoom. `sidewalk.gdshader` keeps its cheap grain/joint pour on LOW-HIGH; at `detail_level` 3 (Extreme) it builds a cracked, worn photorealistic pour matching the reference — gradient-noise patchwork plus damp/organic staining, per-slab tone with a polished wear lift mid-span, warped cell-border hairline cracks with tapering life plus a patchy fine-crazing mesh, pits, sparse brown leaf-litter flecks, spalled width-wandering joint edges, and a height-derived world-space `NORMAL` (screen derivatives) so cracks/joints catch real light, with fine detail faded by pixel footprint. `tactile_paving.gdshader` is the brick-red truncated-dome band at zebra curb ramps and rounded corners: it reads UV2 as local (across, along) px so the dome grid stays square to the paving, and a corner band uses true per-vertex arc length so the outer edge is not stretched; the weathering noise stays world-space. |

### Gameplay systems

| Path | What it does |
| --- | --- |
| `actor_3d.gd` (`ActorMirror3D`) | Mirrors a 2D actor's sprite tree as textured 3D quads with depth, shadows and optional impact deformation. Used by the player, traffic cars and REDNECK pedestrians. Also assigns the additive inner edge-light pass below, probes the sun against the tower colliders so a shadowed actor loses its key rim, and picks the nearest active local emitters (headlights, street lamps). `hurt_flash()` (called by `player.gd.harm` and `pedestrian.gd._damage`) adds a brief red fill over the actor's whole silhouette through the edge-light shader's `hurt_*` uniforms; on presets without the rim pass it attaches a temporary flash-only `next_pass` and removes it when the flash ends. |
| `sprite_edge_light.gdshader` | Stylized inner rim for actors and stacked props: a blurred *directional* outline on the inside of the silhouette, on the side facing each light. `ActorMirror3D` applies it as each actor quad's `next_pass`, and `City3D._prop_mat()` does the same for the batched flat prop slices (palm trunks are cylinders and take no sprite rim). `City3D._apply_lighting` pushes the sun/moon/fill colour plus the direction towards the sun/moon through `ActorMirror3D.set_edge_light()` and `City3D._update_prop_edge_light()`, `ActorMirror3D._probe_sun_shadow()` supplies per-actor shadow visibility (three throttled 3D rays against the layer-1 tower/sign colliders), and `City3D._refresh_rim_lights()` hands the twins the active `rim_lights` group (car headlights + streetlight pool) for their local lobes. |
| `traffic.gd` | Procedural traffic: spawns cars out of view, routes them along the road graph, turns at junctions, maintains a car budget. Owns `_lane_centers()` / `legal_lane_offsets()` (the one legal-lane formula used by placement, turn projection and car swerving) and `swerve_bounds()` (the drivable lateral band a physics swerve may use; both subtract the road's `parking` bays so AI stays on the carriageway and never rails into a parked car), plus the cached `traffic_cars()` fleet list (rebuilt after each spawn/relocate pass), which `car.gd` reads instead of re-walking the child list with `is_in_group()` every frame. `spawn_stolen_car()` plants a hijacked curb slot as a claimed, driverless `TrafficCar` (never relocated, excluded from the AI count). A layout rebuild (map edit) queue_frees and re-seeds the whole fleet and returns a riding player to foot; the cache skips queued cars, and every reader still validity-checks a cached node before casting it (casting a freed instance errors). |
| `pedestrians.gd` | Procedural REDNECK pedestrian manager: builds one sidewalk route per sidewalk-capable road from `City.get_road_frame()`, matches the crossing zebras that belong to each road, seeds walkable spawn spots, and recycles peds outside the camera view like traffic. `_add_links()` records, per route junction, the zebras owned by a different road there (the side-street crosswalks) so a fleeing walker can cross a corner instead of holding it. Spawn-spot picks are weighted by distance to the nearest building footprint, so walkers cluster in built-up districts and stay sparse through empty blocks, park and coast. Owns the shared `PedestrianInterest` scorer (one per manager) and hands each walker a gaze target on request. Caches the fast-car `threat_cars()` feed (refreshed with the 10 Hz crossing feed) that each walker scans for an imminent collision, indexes the static parked-car rows (`_parked_obs`/`_parked_grid` + knocked set) and answers `car_block_at()` (live traffic + loose + parked) plus a car-aware `dodge_spot_clear()` so walkers step around cars instead of dashing into them. `hear_gunshot()` answers by bravery: LOW/MED walkers flee, HIGH walkers draw and fire back (see the bravery rule); it keeps the `hostile_pedestrians` group feed. |
| `pedestrian.gd` | One REDNECK walker (`REDNECK1-body/head.svg` via `ActorMirror3D`): advances along the route's arc position on the sidewalk center offset plus its own keep-right `_lane` (right half of the strip, so same-direction walkers spread instead of single file), turns at gapped junction blocks and crosses at matched zebras (curb wait, crossing speed, body/head walk bob); a fleeing walker instead crosses the junction's side street on its zebra (`_flee_cross_side_street`) and keeps running along the same road. Its hands reuse the player's `hands-L/R.svg`, seated on the body's shoulder tips and swung fore/aft with the walk, swapping to the closed `hands-L/R-FIST.svg` fists (popped over the body) while brawling, with a fist block (`is_blocking()`: the lead fist sits in front of the face and `receive_punch()` is negated while brawling but not mid-swing, so a landed swing still hurts). Head look-at: holds a gaze on the best nearby interest for a couple of seconds, tracks a moving car, and turns the head (plus an idle torso swivel) within a clamped yaw range; walking walkers get a narrower range and shorter glance holds than standing ones. Traffic dodge (`STATE_DODGE`): a walker whose body/head FOV sees a fast car on a collision course inside `DODGE_HORIZON` dashes sideways off the predicted path and then walks back to the nearest sidewalk; slow/stopped/parked cars are instead eased around via `car_block_at()` (sidewalk sidestep, curb hold, mid-cross bulge — see the walker-dodge rule). Bravery (`_roll_bravery`, LOW/MED/HIGH) + health (`max_health`) drive combat: LOW always flees, MED flees from gunfire but brawls when punched, HIGH fights back with pistol (`STATE_SHOOT` / `retaliate()`) or fists (`STATE_BRAWL` / `receive_punch()`) until it dies or the player escapes, and HIGH never loses nerve at low health. `receive_bullet()`/`receive_punch()`/`receive_blast()` apply damage; at zero health the walker pops out and frees itself. No physics body. Genuine vehicle collision: every car overlap-scans the `pedestrians` group and calls `apply_car_hit()` — below `CAR_HIT_MIN_SPEED` it is ignored (avoidance handles the push), above it the walker takes speed-scaled damage plus a positional fling and always flees (even HIGH), and at/above `CAR_KILL_SPEED` it dies instantly regardless of health or bravery. |
| `pedestrian_interest.gd` (`PedestrianInterest`) | Per-manager head-look candidate scorer. Indexes buildings (aimed at the nearest wall point) and `floors` empty block slabs/plazas into a coarse grid per map build, and re-scans the `traffic.traffic_cars()` fleet at 2.5 Hz. Ranks by kind (crashed / off-road car > moving car > building > empty space), distance, motion and offset from the walker's facing cone; moving cars return their node so the head tracks them. Off-road tests (`City.road_at()`) run only for abnormal cars (crashed, damaged, claimed or driven), never for ordinary rail traffic. |
| `car.gd` (`TrafficCar`) | One traffic car: lane following, braking (queued cars hold half a visible body length of clear asphalt between bumpers — see `_stop_spacing()`), junctions, player collisions/fling, pedestrian run-over (`_check_pedestrian_hits()` overlap-scans the `pedestrians` group every physics tick — walkers have no physics body — and calls `apply_car_hit()` with a `PED_HIT_KEEP` bumper-drag dip; slow turns injure, cruise speed kills instantly), enter/exit (`can_be_entered()` speed/driver gate, `can_enter_from()` side-hug test, `get_enter_side_point()` door-side stance for the player's auto-run), `make_stolen()` for hijacked curb slots (claimed, driverless body at an exact pose until boarded), deformation, crash particles, skid marks, headlights, synthesized pass-by audio and material-aware crash-impact audio (`_play_impact`, fired from `_crash_fx` with the actual collider for car-to-car and wall/prop hits; closing speed continuously equal-power crossfades adjacent severity layers and scales gain/pitch). AI cars also predict other cars' trajectories and, when braking alone would not clear it, hand over to the driven-car physics and swerve to a clear off-lane escape line (see the evasive-swerve rule below). Player-driven cars leave the rails for throttle + steering-velocity physics: `_steer_vel` yaw inertia, world-space velocity, and finite tire grip, so a full-lock turn at speed drifts and can spin out. Wall-branch contacts call `_knock_parked_if_any()` before the prop knock: a static parked car hands off to `parked_car.gd`, and an already-loose one takes a shove. Its spotlights join the `rim_lights` group so nearby actors pick up a headlight rim. A gunshot whose path crosses the driver seat knocks the AI driver out; the car loses throttle and brakes but keeps its momentum, coasting down under drag until a collision or the end of its rail stops it (following traffic still brakes behind it). Its own body damage also hurts a player driver: `_register_impact` and a cabin bullet hit call `receive_car_crash` on the rider (see the crash-damage rule). |
| `car_paint.gdshader` | Painted `Body` material (installed by `car.gd._install_paint`): texture alpha scissor, sun/moon lighting/shadows, the bright traffic tint, a subtle specular sheen and a faint procedural sky/cloud reflection. Uses the same mirror-of-the-sky-above-the-camera trick as `water.gdshader`; the cloud field is UV-anchored with a per-car seed and slow drift so driving does not make it strobe. Carries the edge-light `next_pass` over from the generic material. |
| `parked_car.gd` | Loose parked car (`RigidBody2D`) spawned by `City.knock_parked_car()` after a hit. Reuses the traffic-car Body/Lights art through `ActorMirror3D` and the same `car_paint.gdshader` tint table as the batched quads, with a rectangle hitbox and zero gravity. `launch()` applies the striker's velocity (capped) plus an off-centre spin; high material friction (4.0) and linear/angular damping plus an explicit `BRAKE_DECEL` (3,200 px/s², after a short impact throw) simulate the parked car's brakes, so it stops quickly instead of coasting. Deforms exactly like a traffic car (`_register_impact` crash dents with the collider footprint + elastic squash + crumple, `receive_bullet_impact` dimples, shove/blast dents inside `receive_car_hit`, wall slides dented via `body_entered` at the pre-contact speed). `receive_car_hit()` lets moving cars shove an already-loose one. A sliding loose car also overlap-scans walkers (`_check_pedestrian_hits()`) and kills/injures through `apply_car_hit()`. The batched static copy is hidden by `City3D` via the `parked_car_knocked` signal. |
| `vehicle_audio.gd` | Six recorded CC0 engine loops (`engine_streams()`, idle through high RPM) plus deterministic runtime-synthesized pass-by whoosh and crash-impact one-shots. The player equal-power crossfades adjacent engine layers using speed and the car's `drive_throttle`; the old single oscillator loop is gone. Impacts have four severity layers × three event variants × four surfaces (car / masonry / metal pole / wood). Each combines chassis/contact hits, staggered crumple bursts, independently damped inharmonic panel modes and individual glass/grit/splinter events rather than one continuous crash-noise envelope. Engine/whoosh/impact each have their own bus; the impact bus adds a subtle short outdoor reverb. `impact_stream(weight, variant, surface)` is shared and cached; all 48 streams (~2.4 MB) are prewarmed by the first car. |
| `wind_ambience.gd` | Natural background wind bed, added by `main.gd` as a non-positional `AudioStreamPlayer` (`WindAmbience`). The stereo loop is synthesized once from filtered noise (two-pole low rumble, decorrelated mid/high bands) and slow incommensurate gust LFOs, then stage-built across frames (`GEN_CHUNK`/`ENCODE_CHUNK` under `FRAME_BUDGET_US`) so the loading bar keeps animating. The first `CROSSFADE_S` of the head is equal-power blended with audio generated past the loop end, so the loop seam continues the noise instead of clicking. No imported recording. `pause_menu.gd` parks it with every other stream. |
| `bullet.gd` (`Bullet2D`) | Projectiles with smoke trail and impact burst; raycast against layer 1 so bullets cannot tunnel. A hit asks traffic cars for a small permanent panel dent (`receive_bullet_impact`) and passes the flight direction so a through-shot across the driver seat can disable the car. Loose parked cars dent the same way; a hit on a still-parked curb slot routes through `City.dent_parked_car()`, which swaps the slot to a frozen dented visual (the batched quad cannot dent per instance). `spawn(..., hostile)` flags NPC rounds: their impact calls `harm()` + screen shake on the player, while player rounds segment-test the live `pedestrians` group and call `receive_bullet` (pedestrians have no physics body; all braveries are shootable). Gameplay is 2D; the visible tracer/trail/impact are flat quads and CPU particles in the 3D world under `City3D` (see `fx_3d.gd`). |
| `fx_3d.gd` (`Fx3D`, preloaded) | Shared "2D layer in 3D" helpers for transient world FX: one `Fx3D` root under `City3D`, the `FX_Y` height, the shared puff mesh and the lit/additive particle materials. Bullets and crash bursts parent their quads/particles here so towers occlude them and the sun/moon/shadows/street lights shade them. Not a global class: `const Fx3D = preload("res://fx_3d.gd")`. |
| `crash_fx.gd` (`CrashFX`) | One-shot spark/smoke/debris burst at hard car impacts. The 2D node is only the pile-up bookkeeper; the visible `CPUParticles3D`s live under `City3D` via `fx_3d.gd` (sparks unshaded/additive, smoke and debris lit). |
| `blood_fx.gd` (`BloodFX`) | One-shot blood burst whenever an actor is hurt (`pedestrian.gd._damage`, `player.gd.harm`). A directional `CPUParticles3D` spray of dark droplets is paired with flat splatter quads in a `MultiMeshInstance3D` at `BLOOD_Y` (above the raised sidewalk/tactile band, no z-fighting and no collision), laid along the hit direction. One material per burst holds full colour for `HOLD_LIFE` (22 s), fades over `FADE_TIME` (9 s), then frees its 3D holder; `MAX_FX` (group `blood_fx`) caps live bursts. The 2D node only books the effect; the visible geometry lives under `City3D`'s FX root, and lit splats take the sun/moon/shadow/streetlight passes. Paired with the actor's brief red `ActorMirror3D.hurt_flash()`. |
| `dynamite.gd` (`PlacedDynamite`) | Placeable dynamite: the dynamite weapon drops a fused stick ahead of the player (`player.gd _place_dynamite` → `PlacedDynamite.spawn`), which sits 4 s (`FUSE_TIME`, blinking in the last second), then explodes and leaves a persistent ash scorch (`dynamite_ash.svg` at `ASH_Y`, capped at `MAX_ASH`). Any other fused stick inside `BLAST_RADIUS` detonates at once via the public `detonate()` (`_exploded` guard makes the cascade safe), regardless of remaining fuse time. Blast damage falls off linearly with proximity (`blast_damage`: 12 at the centre, ~1 at the `BLAST_RADIUS` rim, 0 beyond): pedestrians take it through `receive_blast` (bravery answers like a bullet hit), the on-foot player through `harm()` plus range-scaled shake, traffic cars take a dent (`receive_bullet_impact`) plus a radial shove (`receive_crash_impulse`), static parked cars are knocked loose (`City.knock_parked_car`, whose pending dent crumples the new body) with the same radial shove and loose parked cars take the dent through `receive_bullet_impact` plus the shove through `receive_car_hit`. Gameplay is 2D; the stick/blast/ash are flat lit quads under `City3D` via `fx_3d.gd`. The blast flash is additive (`BLEND_MODE_ADD`, 1.25x the original flash at `BLAST_SCALE` 8.125, late-transparent `render_priority`) that eased-pops (ease-out cubic to `BLAST_POP_GROW`) and snaps out (ease-in quad fade) over `BLAST_SHOW_TIME` (0.1 s), with a red-orange `OmniLight3D` flash dying on the same fade curve; the stick quad is freed (not hidden) at detonation so no placed art ever shares pixels with the additive flash, the live stick rides at `PLACED_Y` above the ash stack and each new scorch sits one `ASH_Y_STEP` above the last, so fresh sticks and newer blasts always read in front of old ash (with matching `z_index` stacking on the 2D fallback). The lingering scorch is the ash art at 220% (`ASH_SCALE` 2.2) and 30% opacity (`ASH_OPACITY`). The boom is a one-shot top-severity `VehicleAudio` masonry impact (no imported recording). |
| `skid_marks.gd` (`SkidMarks`) | Shared fading tire-mark layer. Strips are depth-tested flat quads in the 3D world (not 2D `Line2D`s), so cars occlude them; the manager stays under `Traffic` and parents its geometry to `City3D`. |
| `map_editor.gd` | Runtime editor: roads, buildings, floors, props, eraser, palette, save/load, camera pan/zoom, undo steps. Takes over player input while active. Its overlay is viewport-culled and the in-progress road ghost is sample-capped (see the editor overlay rule below). The Road tab's **Curb parking** switch mirrors the hovered road and toggles it (adding/removing the bays and widening/narrowing the road automatically), falling back to the default for new roads when no road is hovered; the road-width label shows travel vs total width of the next road, and "Apply style" pushes the switch too. Hover is frozen while the pointer is over the panel, so hover-based buttons act on the road you were pointing at. |
| `minimap.gd` | Bottom-left north-up minimap (`Control` in the `HUD` CanvasLayer). Caches the island/beach outline (plus its bounds), road polylines and building footprints once per `City.map_changed`, then pans a clipped 64k-world-px window around the player at a throttled 20 Hz redraw (`REDRAW_HZ`) and draws a facing arrow (car heading while driving). `set_route()` overlays the pause menu's A* waypoint route in yellow (decimated to ~320 points for the 20 Hz pass) plus the waypoint pin or an edge chevron when it is off-panel. Ignores mouse/touch input. |
| `route_guide.gd` (`RouteGuide`) | World-space gold guide arrow for the pause-map waypoint, added under `City3D` by `main.gd` and fed the same `route_changed` feed as the minimap. While a waypoint is set it floats a flat dark-cased chevron just ahead of the player/car and aims at the nearest route sample plus a speed-scaled look-ahead (`LOOKAHEAD_ON_FOOT` 900 px / `LOOKAHEAD_IN_CAR` 2000 px), so it swings into a corner before the junction; once the street path ends it points at the waypoint's off-road connector. The arrow sits at `GUIDE_Y` 34 (above the raised sidewalk, below the actor quads), scales up while riding, bobs gently and eases its yaw; it hides within `ARRIVE_RADIUS` of the destination. The cached path plus local nearest-index search (full scan only on the first query/teleport) keeps the per-frame cost constant. |
| `aim_guide.gd` (`AimGuide`) | World-space aim chevron (yellow, red while the aim ray would hit a pedestrian or traffic car before any wall; fists use the punch cone/range) that orbits the on-foot player and points where they aim. Added under `City3D` by `main.gd`; the outer node sits on the player and yaws onto `player.facing_dir()`, the inner quad rides `ORBIT_RADIUS` 481 px ahead on local +X so the `aim_guide.svg` nose (transparent tail → opaque tip) points outward. Flat XZ mesh at `GUIDE_Y` 38, unshaded alpha texture so it reads day/night, with `no_depth_test` + late `render_priority` so it stays on top like a UI element (towers never occlude it). Hidden while dead, riding, editing or with the weapon wheel open. |
| `pause_menu.gd` | Pause overlay (`Control` in the `HUD` CanvasLayer, added last so it draws above the HUD minimap). Opens on `Esc` or window focus loss (`Window.focus_exited` + `NOTIFICATION_APPLICATION_FOCUS_OUT`), set `SceneTree.paused`, parks playing audio streams, clears the touch layer's held input (`reset_input()`) and hides the CanvasLayer-10 touch controls, and animates a full-screen `pause_blur.gdshader` ColorRect from clear to blurred/dim; `RESUME`/`Esc` fades it back and unpauses. Lays out the mockup header (`von_city_logo_horizontal.svg` on the left, right-aligned `PAUSE`), the map panel, waypoint status (`ROUTE · …` / nearest-street distance) and the `−` `+` `CENTRE` `CLEAR` `RESUME` buttons in Rubik (`assets/fonts/Rubik-VariableFont_wght.ttf`, weight picked through `FontVariation`). Owns the waypoint and mirrors every plan through `route_changed` to the minimap and the world-space `RouteGuide` arrow. Disabled while the title screen's loading gate owns the screen (and refuses to pause until the game scene is current, so the title's hand-over fade cannot be frozen); also disabled while the runtime map editor is active (`_editor_active()`), so `Esc` there leaves the editor instead of freezing it. A hijack minigame owns `Esc` first: the first press cancels the attempt instead of pausing (focus-loss still aborts it and opens the map). |
| `pause_map.gd` | Interactive pause-map canvas. Reuses City road polylines (160 px sampling), building footprints and the IslandShape outlines, draws them with cached AABBs and `map_sketch.gd` clipping, and supports drag/WASD panning, wheel zoom, a scale bar/north marker, the player arrow, the waypoint pin (or an edge chevron), and the route (gold casing + line, dashed off-road connectors, street-access ring). Buildings appear once the visible width is under 120k px; redraws only on interaction/resize/map edits, since the game is paused. Emits `waypoint_pressed` / `waypoint_cleared`. |
| `road_path.gd` | Road-network A* for the pause map. Builds a compact graph from `City.get_road_frame()`: one shared node per junction, road endpoints, and endpoint attachments where a stub lands on another centerline; edges carry real arclength and their road context for curve resampling. It builds its own segment index for the one-time graph pass and drops it afterwards (the shared frame does not retain that grid). `compute_route()` snaps the player and waypoint to the nearest centerline *in the start road's connected component*, then plans with a binary-heap A* (Euclidean-to-goal heuristic); a waypoint inside a block ends at its nearest street access and the UI reports the remaining off-road distance. The graph is rebuilt lazily after `map_changed`; typical shipped-island queries are a few ms (see `road_path_probe.gd`). |
| `map_sketch.gd` | Shared pure-geometry helpers for the minimap and pause map: AABB bounds, island-outline decimation, Liang-Barsky segment clipping and Sutherland-Hodgman polygon clipping. |
| `pause_blur.gdshader` | Full-screen pause backdrop: samples `hint_screen_texture`, applies a two-ring disk blur scaled by the animated `blur_amount`, desaturates and dims. `detail_level` (QualitySettings.shader_detail) drops the outer ring on LOW; `pause_menu.gd` picks the radius per preset. |
| `console.gd` | Runtime developer console (`Control` in the `HUD` CanvasLayer, hidden until `/`). Owns the keyboard while open (disables `player.input_enabled`, parks an active map-editor session) and parses tiny commands via `_run_command()`: `set_time morning\|noon\|sunset\|sunrise\|night` snaps `City3D.set_time_of_day()`, plus `time`, `show_coords [on\|off]`, `fraps [on\|off]` (top-left FPS counter), `dev_mode [on\|off]` (toggles the sibling `DevInspect` hover inspector; see `dev_inspect.gd`), `quality [low\|medium\|high\|extreme]` (applies the pure preset for this session, ignoring the saved custom overrides — it does NOT write `user://von_city_settings.cfg` — and triggers a city rebuild), `clear`, `help`. `Esc` closes. |
| `dev_inspect.gd` | **Developer inspect mode** (`dev_mode on\|off` in the console). A mouse-ignore `Control` in the `HUD` CanvasLayer (added by `main.gd` before the pause menu) that hover-hit-tests walkers (radius around the body) and traffic cars (their own `hitbox_half()` oriented box), rings the selected body in the world, and prints a live readout in a top-right panel. Every walker also draws a short faint outline of its own sidewalk-strip window (`pedestrian.gd` `debug_path_window()`); the hovered (sticky) walker adds its full route outline (`debug_path_full()`), one tick per zebra (`debug_zebra_ticks()`), its active crossing/dodge legs (`debug_path_extra()`) and a heading tick. Pedestrian lines cover state/timers, route arc/side/dir, zebra/block/junction counts, crossing wait, head-look kind/score/hold/yaw and flee/hostile timers; car lines cover rail route/arc/dir/lane, mode (rail/turn/swerve/derail/crash), driver state, damage, junction plan and T-bone/swerve timers. Ctrl+C copies the readout with `DisplayServer.clipboard_set`, except while a `LineEdit`/`TextEdit` owns focus. The selection is sticky until another body is hovered or dev mode is turned off. **Buildings** are picked too (`City.building_at()`, non-sticky): the panel shows footprint/height/faces/texture state and a cyan footprint outline marks the walls plus each face's a→b direction. A left click exports the editable UV sheet (see `building_texture.gd`), attaches the folder to the building, and calls `City3D.refresh_towers()`; later clicks re-apply the painted `albedo.*` without touching `base.svg`. The texture line shows the active file plus its pixel size, the atlas size, and a `WARNING texture aspect != atlas` when a trimmed/resized export would read as warped; a `base.*` name gets a `save painted art as albedo.png` hint. `Ctrl+click` force-re-exports (with a `.bak` of the previous sheet), `X` clears the texture (files stay) and `O` opens the folder. Clicks/key actions are ignored while the map editor is editing or the console is open, and a consumed click calls `player.block_fire()` so exporting does not also shoot. Read-only for actors: it formats `pedestrian.gd`/`car.gd` `debug_info()` and maps the cursor with `City3D.ground_point()` / `world_to_screen()`. |
| `building_texture.gd` | **Dev-mode building wall textures** (static helpers; preloaded by `dev_inspect.gd` and `city_3d.gd`). `build_layout()` unwraps a building into one upright rectangle per wall (canonical winding: the exterior is to the right of each a→b edge, so a wall reads left→right as seen from outside) plus one top-down roof rectangle, shelf-packs them into a ≤2048² atlas at a uniform area-based texel density, and returns normalized UV rects. `export()` writes `user://building_textures/b_<x>_<y>/`: `base.svg` (pure color blocks, wall hue keyed to the outward compass side and a neutral grey roof; no text or guides), `layout.json` (face→UV metadata, authoritative for the renderer) and `README.txt` (painting/re-import rules); existing files are kept unless `force`. `load_layout()` (mtime-cached) and `load_texture()` (picks `albedo.png/jpg/webp/svg`, falls back to `base.png/base.svg`) are the runtime side; `image_size()` / `atlas_size()` feed the dev panel's size/aspect warning. A `force` re-export copies the old `base.svg`/`layout.json` to `*.bak` first, so Ctrl+click cannot silently destroy hand-painted art. The SVG is generated as text and rasterized with `Image.load_svg_from_string`. |
| `quality.gd` (`class_name QualitySettings`, autoload `QualityBoot`) | **Performance presets + per-knob overrides.** `PRESET_VALUES` holds each profile's base values and `KNOBS` declares the editable settings (label, kind, range/options) that the title panel builds itself from. One `--quality low\|medium\|high\|extreme` switch, the title-screen **Settings** panel, or auto-detection resolves the profile; the panel can then override any knob, and `apply(preset, with_overrides=true)` merges the overrides on top. The knobs cover internal render scale, shader detail, shadow atlas + sun/prop shadow casting, the sprite rim pass (actors/props), palm sway, streetlight/headlight budgets, traffic/pedestrian caps, minimap redraw rate, water tessellation, actor-rim solve rate and the physics tick rate. Applies before any scene builds (autoload `_enter_tree`). The profile and overrides persist in `user://von_city_settings.cfg` (`[quality] profile="auto\|low\|medium\|high\|extreme"` plus `[overrides]`); the profile beats auto-detection, and `--quality` beats everything for that run (overrides are ignored and nothing is saved). Picking a profile or **Reset to profile** clears the overrides. `set_render_scale_suspended(true)` holds the render scale at native (the title screen uses it so its text stays crisp). Modules read the static knobs at build time, so a runtime change needs a city rebuild (the console command does it with the pure preset). **Warm grade is on every tier** (warm noon sun/fill/ambient, ACES tonemap + gentle saturation in `_apply_lighting`, unconditional warm branches in the road/sidewalk/grass/crosswalk shaders). **Extreme** (`shader_detail` 3, the `grass.gdshader` photographic turf plus the `sidewalk.gdshader` cracked/worn photorealistic pour plus the `road_asphalt.gdshader` rougher pour, 4096 shadow atlas, denser foliage via `_build_foliage`, 64 streetlights, 32 cars / 36 peds, elevation-scaled shadow softening) is opt-in only — auto-detection never returns it. Night is lifted (moon ~0.38→0.22, fill 0.20, ambient 0.34, brighter sky) so it stays readable. |
| `lowend_bench.gd` (`lowend_bench.tscn`) | **Hardware simulator / low-end benchmark.** Runs the real game at 1366x768 with the target preset, then (a) samples five spots, (b) measures the resolution-independent vs per-pixel cost by re-sampling at two render scales, (c) scales each bucket by a documented hardware ratio (Celeron N2840 CPU ≈ 1/6 single-thread, Bay Trail 4-EU GPU ≈ 1/7 fill) and prints a predicted fps plus PASS/WARN/FAIL against a 30 fps budget, and (d) gates memory (`--tab-mb`, `--video-mb`). `--simulate` replays the worst spot with the predicted frame time injected so the pacing can be felt; `--calibrate` scores the local CPU. The ratios are `--cpu-scale`/`--gpu-scale`. |
| `mobile_controls.gd` | Touch twin-stick/aim/buttons layer: floating left move stick on foot, a bottom-right aim stick (deflection faces the player and holds fire through `aim_holding`), tap-to-fire + swipe-to-look on the rest of the right side, hold-to-drive `<` `>` + `^`/`v` buttons replacing the sticks while riding (clickable on desktop too), and the `RUN`/`WPN`/`CAR` buttons; desktop on-foot builds are unaffected. |
| `profile_load.gd` | Headless load profiler for the city build (optional `-- <map.json>` to profile another map). It disables `City.autoload_default`, so exactly one map is loaded instead of building the shipped default first, and reports the real one-load `TOTAL`. |
| `fps_bench.gd` (`fps_bench.tscn`) | Windowed FPS benchmark: turns off vsync and the FPS cap, teleports the player across ten shipped-island spots (spawn, two downtown views, park, stadium, airport, road circuit and both coasts), settles each view, then samples engine frame deltas into avg / 1% low / worst FPS plus draw-call, object, primitive and live car/ped counts. Flags after `--`: `--night`, `--seconds`, `--settle`, `--warmup`, `--width`/`--height`, `--json`, `--verbose`. Refuses to run headless (no GPU). The player is parked with input off but still has physics, so passing traffic can shove it and move the camera mid-sample: expect up to ~30% spot-to-spot run variance. For attribution use `_perf_probe.tscn` (bisect) or re-run and compare the best of several runs. |
| `_perf_probe.gd` (`_perf_probe.tscn`) | Windowed **perf bisect**: loads `main.tscn`, freezes the traffic/pedestrian managers, hides the 3D actor twins and pins the player, then re-samples FPS/p50/draws/prims/objects with one rendering feature disabled at a time (`Props.visible`, prop rim `next_pass`, prop/street shadow casting, sun shadows, shadow-atlas size, `Streets`+`Towers`/`Ground` visibility, and "restore the old world-spanning prop AABB" for an A/B of the cell culling). Args: `-- --pos X Y`, `--seconds N`, `--config LABEL` (one config only). Read absolute numbers as ranges: an identical config can swing ~30% between samples on a laptop GPU. |

### Data, assets and fonts

| Path | What it does |
| --- | --- |
| `large_city.json` | **Shipped default city map** (`res://large_city.json`), loaded on first boot. Schema `version: 8`, `_meta.map_version: 15`; produced by `generate_realistic_city.py --road-signs --seed 27` at **1× world scale** (props keep their authored size), pure generator output with no hand fixes. Current shipped content: 218 roads (36 with a 360 px curb parking bay per side; ~2,300 parked cars at runtime), 1,061 buildings, 578 floors and 3,823 props (276 stop signs + 12 keep-rights, 275 stop/yield panels), with a single connected public road graph (the one-way race pit joins the circuit). POIs beyond the civic core: VON FAIR (35000, 45000), STARLITE DRIVE-IN (100000, -65000), SEAVIEW RESORT (95000, 118250), prison (18000, -82000) and outlets (105000, 78000). `_meta.landmarks` drives the preview labels and the tour/bench spots. |
| `assets/island_shape.svg` | Island shoreline artwork (an archipelago: one large main island, one long southeast island and four islets) baked into `island_shape.gd`; the same artwork is kept as `new_island_shape.svg` at the project root. |
| `assets/objects/` | Prop slice SVGs (`pt-*` palms, `st-*` avenue lamps, `sl-*` streetlights, `up-*` utility poles), the decorative ground-foliage art (`foliage_fern.svg`, `foliage_shrub.svg`, `foliage_grass.svg`), bullet sprite, and `palmtree.txt` / `avenuelamp.txt` / `streetlight.txt` Scratch slice exports. |
| `assets/actors/` | Player body/head/hands, REDNECK1 body/head/shadow, crosshair, muzzle flash, gun/hand art, weapon sounds. The legacy `PricedownBL.otf` remains but is no longer loaded. |
| `assets/fonts/` | `Rubik-VariableFont_wght.ttf` (OFL) — the pause menu/HUD face. `Archivo-Variable.ttf` (OFL) — the weapon switcher/wheel face. Both are one variable file; `pause_menu.gd` and `weapon_hud.gd` build `FontVariation`s (the `variation_opentype` key must be the integer fourcc `0x77676874` for `wght`). |
| `assets/von_city_logo_horizontal.svg` | Wide VON CITY lockup used by the pause header (imported at `svg/scale=2.0` so it stays crisp at 1080p). |
| `assets/vehicles/car.svg` | Authored traffic-car artwork. `car_body.svg` (painted shell, the only layer traffic tints) and `car_lights.svg` (glass, lamps, trim; never tinted) are generated from it by `split_car_layers.py` and are what `car.gd` loads. |
| `assets/audio/engine/` | Six mono 44.1 kHz WAV recordings from idle through high RPM, preloaded by `vehicle_audio.gd` and crossfaded by `player.gd`. **domasx2 / CC0**; source, mirror and license links are in `CREDITS.md` beside the loops. Keep the WAVs and their `.import` files together. |
| `assets/music/title.mp3` | Title screen music (**FEX — Subways Of Your Mind (Instrumental)**); credit SVG beside it. |
| `assets/von_city_logo.svg`, `assets/godot_logo_text.svg` | Title/splash art. |
| `stopFront.svg`, `stopBack.svg` | Two-faced stop sign art (kept at project root); lettering is baked as paths because Godot's SVG importer drops `<text>`. |
| `HWYG*.TTF` | Highway Gothic fonts used to author sign/lettering artwork; not loaded at runtime. |
| `icon.svg` | Project icon. |

### Tools, generators and dev artifacts

| Path | What it does |
| --- | --- |
| `generate_realistic_city.py` | **Current shipped-map generator.** Builds an asymmetric metropolitan region on the enlarged island: a compact rotated downtown with frontage rows and courtyard blocks, older midtown/residential grids with fragmented street runs, two curved estate/cul-de-sac subdivisions, a six-lane beltway with eight one-way slip-road gateway interchanges and radial arterials snapped onto local centerlines, stadium circulation, a working west port, an east regional airport whose runways/taxiways are floor geometry (no AI traffic routes), a north-east road circuit with a merged pit lane, two coastal villages, a lake district, farm belts and clustered woodland. The authoring pass clips road centerlines to the island, rejects building/floor sectors outside it or through reserved landmarks, checks building perimeter road clearance with a segment grid, merges frontage paving, prunes street components that do not join the main graph, and writes a spatial metadata block. `--out`, `--seed`, `--scale` (default `1.0`; prop sizes preserved), and `--road-signs` (runs the MUTCD completion pass but restores intentionally unsidewalked farm/nature lanes). A deterministic share of each urban role (`PARKING_SHARE`, `parking_roll()`) gets a `PARKING_LANE_W` bay on each curb: `add_road()` stores `width = base travel width + 2 * parking` plus the `parking` key, while the shader/traffic keep the travel lanes at the original width. Rural/highway/arterial/ramp roles never get bays, and hand edits use the map editor switch. Current shipped counts/load are recorded in the `large_city.json` row. |
| `generate_large_city.py` | **Legacy generator**, retained for its geometry/prop helpers and for reproducing the previous concentric-grid island. It still emits schema v8 but is no longer the source of the shipped map; do not overwrite `large_city.json` with it. Its header describes the former ring/diagonal/roundabout layout. |
| `mutcd_audit_fix.py` | Audits and completes map signage. Uses arclength midpoints, real approach tangents/right shoulders, asphalt-clearance checks, dedupe, roundabout yields, and facility-level one-way entries; it never uses the old fixed southeast stop offset or per-arc DO-NOT-ENTER plants. `--in/--out`, `--check-only`, `--fix`, `--map-version`; `--prune-on-road-signs` can clean legacy in-asphalt signs (median keep-right signs exempt). A second fix pass is idempotent. |
| `osm_import.py` | Imports real Detroit OpenStreetMap data (Overpass) as game roads/buildings, projected and clipped to the island. `--bbox`, `--tiles`, `--no-clip`, `--install` (copies to the `user://` save). |
| `run_reconvert.py` | Re-runs `osm_import.py` from the cached `detroit_downtown_osm_raw.json` into `detroit_downtown.json`. |
| `bake_island_shape.py` | Bakes `assets/island_shape.svg` into `island_shape.gd`. Every closed SVG subpath becomes one landmass ring (M/L/H/V/C/S/Q/T/Z, relative/absolute; curves split 8x), the largest ring is the main island and the rings are translated/scaled so its bbox is 72,000 base px wide and centred on the origin (the legacy single-island frame the shipped map is authored in). Re-run after editing the shoreline, then regenerate `large_city_preview.png` and run the island audit. |
| `scale_map.py` | Uniformly scales a map JSON (`--factor`) while leaving prop instance sizes (`radius`, `foot`, `hscale`, `slices`) untouched; road `parking` bay widths scale with `width`. Writes a `.pre_scale.bak` on in-place runs. Used to migrate maps between world scales and importable by the generators. |
| `preview_large_city.py` | Renders a map JSON to a top-down PNG (needs Pillow). Reads `_meta.landmarks` for labels (legacy coordinates are only a fallback). Documentation only; draw roads from control points, so curved roads look angular there. |
| `eyesore_audit/audit_island.py` | Read-only shoreline validator for any map: samples road centerlines, building/floor perimeters and prop centers against every baked ring in `island_shape.gd`, reports off-island geometry and roads whose asphalt half-width crosses the waterline. Run it after moving any coastal landmark or port. |
| `eyesore_audit/realistic_map_stats.py` | Counts roads/buildings/floors/props, road classes/layers, heights, prop mix, island bounds and `_meta` for a generated candidate. |
| `split_car_layers.py` | Splits `assets/vehicles/car.svg` into `car_body.svg` + `car_lights.svg` (same canvas). Re-run after redrawing the car art, then let Godot re-import. |
| `godot_inline_html.py` | Exports the Godot Web preset and inlines the engine/PCK/WASM into one HTML file. The large payload files are gzip-compressed and base64-encoded, then decompressed in the browser with the native `DecompressionStream` (the fetch shim returns the uncompressed bytes, so Godot's loader is unchanged); small files such as the audio worklets stay raw. `--no-compress` stores the old raw form and `--gzip-level`/`--zopfli` trade build time for size. Used by `build-von-city-html.bat`. |
| `build-von-city-html.bat` | One-click Windows build → `von-city.html` (gzip-inlined, ~22 MB). The Web preset excludes dev screenshots (`*.png`), the Detroit/OSM/audit map JSON, the unused Highway Gothic / Pricedown fonts, the legacy `prop_billboard.gdshader` and the probe/tour/bench scenes; generated screenshot folders carry `.gdignore`, so the PCK does not pack ~400 MB of documentation captures. |
| `tour.tscn` / `tour.gd` | Screenshot tour of the procedural island → `tour_shots/` (generated, gitignored). |
| `road_tour.tscn` / `road_tour.gd` | Screenshot tour of known road/junction problem spots → output dir argument. Explicitly disables the pause menu at startup and every stop so focus loss cannot freeze an unattended capture at the spawn view. |
| `quick_shot.tscn` / `quick_shot.gd` | One-shot screenshot at `-- <x> <y> <zoom> <out.png>`. |
| `traffic_probe.gd`, `road_probe.gd` | Headless traffic/road diagnostics. |
| `road_path_probe.gd` | Headless pause-map road-A* probe: loads one map (default `large_city.json`, optional path argument), builds the graph, routes 24 random street pairs plus block/coast/water waypoints, and prints graph size, plan times and street vs off-road distances. |
| `probe_*.py` | Small JSON inspection scripts for map debugging. |
| `send_file_online.py` | Uploads a file to `https://online-clipboard.online/send-file-online/` (`python send_file_online.py von-city.html [--verify]`) and prints the 6-digit code; replicates the browser's create-cache + S3 POST flow with stdlib only. |
| `Actors.sprite3`, `ObjectEditor.sprite3` | Scratch source projects/reference exports from which gameplay and prop rendering were ported. |
| `detroit_downtown.json`, `detroit_downtown_osm_raw.json`, `maps/detroit_downtown.json` | Detroit import output and raw Overpass cache. **Not loaded by default**; use the importer's `--install` or install manually. Downloaded Overpass tiles live in a throwaway cache that is not committed. |
| `large_city_preview.png` | Top-down documentation preview of the shipped map. Test-run screenshots (`tour_shots/`, `road_shots*`, probe/variation captures and audit comparison folders) are generated, gitignored and not committed; the Web preset also excludes `*.png` plus the dev map JSON, and artifact folders should carry a `.gdignore`, so Godot neither imports nor exports them (otherwise they add ~250 MB to the web PCK). |
| `highway_gothic.zip` | Font source archive; not used at runtime. |

### Generated / export output (do not treat as source)

| Path | Notes |
| --- | --- |
| `.godot/` | Godot import cache; regenerated. |
| `__pycache__/` | Python cache. |
| `build/` | Export output (e.g. `build/VonCity.apk`, `build/game.html`). |
| `von-city.html`, `*.pck`, `*.exe`, `*.idsig` | Build outputs. `.gitignore` covers `*.exe` and the `von-city.*` web files; other outputs may still be untracked. |
| `*.import`, `*.uid` | Godot-generated metadata; keep them alongside their assets (UIDs are referenced by scenes/scripts). |

## How data and persistence work

- **Default world:** `large_city.json`, loaded from `res://` when no current save exists.
- **Player/editor save:** `user://von_city_map.json` (Windows: under
  `%APPDATA%\Godot\app_userdata\<project user dir>\`). The map editor saves with `F5` and
  loads with `F9`; the game also loads it automatically on boot.
- **Versioning:** `city.gd` stamps `_meta.map_version` (currently `DEFAULT_MAP_VERSION = 15`,
  raised for the shipped v4 map: 218 roads / 1061 buildings / 578 floors / 3823 props with
  VON FAIR, STARLITE DRIVE-IN, SEAVIEW RESORT, prison and outlets POIs; `generate_realistic_city.py`
  `MAP_VERSION` is 15 to match. Validation (`swarm/build_V_validation.md`, seed 27) re-gated to
  PASS after the four generator fixes, and the candidate replaced the shipped
  `large_city.json`) and writes schema `version: 8`.
  A save older than
  `DEFAULT_MAP_VERSION` is backed up to
  `von_city_map.json.pre_v<version>.bak` rather than deleted, so a new shipped map is not
  hidden by an old save. Bump `DEFAULT_MAP_VERSION` when the shipped default city
  changes shape.
- **Map schema:** top-level `version`, `roads`, `buildings`, `floors`, `props`,
  `crosswalks`, `_meta`. `city.gd` `to_dict()` / `from_dict()` are the source of truth;
  missing keys are normalized to defaults for older saves. A building entry may carry an
  optional `texture` folder (dev-mode wall texture, `user://` path; see
  `building_texture.gd`); it is written only when set, so older saves and the shipped map
  are unchanged.
- **Road model:** each road is an open control-point path with `points`, `width`, per-point
  `sharp`, plus `lanes`, `center`, `divider`, `sidewalk`, `sidewalk_w`, `parking` (bay width
  per curb; `width` already includes both bays) and the direction/layer keys. Sidewalks,
  lane paint and medians are derived at build time; junctions and automatic crosswalks (with
  stop bars that gap the median band on divided avenues) are computed from crossings.

## Architecture rules and conventions

- **2D owns gameplay, 3D owns visuals.** Collision and game logic stay on `Node2D`
  (`city.gd`, `building.gd`, `prop.gd`, `player.gd`, `car.gd`); visible city geometry is
  built only by `city_3d.gd`. Do not add visible world drawing to the 2D city node.
- **Keep footprints in sync.** When changing a building/prop/road shape, update both the
  2D collision and the 3D mesh. The code comments call out 1:1 alignment.
- **Raised medians are visual only.** `divider == "median"` islands are drawn by
  `city_3d.gd` from `CityLayout.get_median_runs()` (fed by the cached
  `City.get_road_frame()` polys/junctions/zebras/medians, so the heavy sampling and
  junction search runs once per road change) but add **no** 2D collision: the player,
  traffic cars and bullets pass over them. AI traffic still keeps its swerve band off
  the island (`traffic.gd.swerve_bounds()`), so rail traffic does not drive across it.
  Do not add a median collision body back without updating this rule.
- **Roads grow outward by a shoulder.** `CityLayout.ROAD_SHOULDER_W` (60px) is extra
  asphalt outside each road's authored `width`, per side. `city_3d.gd._ribbon` extends the
  mesh to `width/2 + ROAD_SHOULDER` (UV2 stays world px) while `road_asphalt.gdshader`
  keeps `road_width` = authored width, so lane dividers, edge paint and tire tracks stay
  put and the shader's `shoulder` uniform only moves the gutter to the real asphalt edge.
  Junction discs/arms, the corridor maskers, zebras/stop bars, curbs, sidewalks and
  pedestrian offsets all carry the same shoulder (`City.get_road_frame()` /
  `build_segment_index()` halves and `city_3d.gd`'s `grown` entries include it). With
  `EDGE_INSET` 60 the visible paint-to-curb distance is 120px. Do not widen `width` for the
  shoulder and do not shift `EDGE_INSET` inward: both would take space from the painted
  lanes (the curb parking bays below are the deliberate exception).
- **Some urban roads carry parking bays, and parked cars are one derived list.** A road's
  serialized `parking` width is the parallel-parking bay on **each** curb; the authored
  `width` already includes both bays, so the travel carriageway is
  `width - 2 * parking`. The generator assigns bays to a deterministic share of each urban
  role (`PARKING_SHARE` + `parking_roll()`), not every road; the map editor's Road-tab
  **Curb parking** switch is the per-road authority and calls `set_road_parking()`, which
  adds/removes `2 * parking` from `width` while preserving the authored travel width.
  `road_asphalt.gdshader` (`parking_w` uniform), `traffic.gd`'s
  `_lane_centers()`/`swerve_bounds()` and the generator's building clearance all read that
  same carriageway, while sidewalks/curbs/junctions still use the full widened asphalt.
  `City.get_parking_spots()` is the single source for the cars: dense nose-to-tail slots
  (`PARKING_PITCH` ~ one car + bumper gap) with occasional hashed 1-3-car gaps, tint and
  orientation, on both curbs, cleared **along the road's arclength** against
  `junction.half + PARKING_JUNCTION_CLEAR` (a radial test let a car on the crossing road sit
  in the zebra) plus a small radial guard for nearby junction discs, and against manual
  zebras. `City` spawns one layer-1 `StaticBody2D` per slot (the gameplay blocker);
  `city_3d.gd` `_build_parked_cars()` bakes one body quad per tint + one untinted lamp/glass
  quad per slot into MultiMeshes (one body MultiMesh per tint, one lamp MultiMesh), so a
  knocked car can hide just its own instances; no ActorMirror3D per car. On a hard contact a
  moving car calls `_knock_parked_if_any()`, City's `knock_parked_car()` hides the batched
  slot, retires the static blocker and deferred-spawns `parked_car.gd` (a zero-gravity
  `RigidBody2D` with the same art/tint, hit velocity and off-centre spin). Loose cars are
  capped by `MAX_DYNAMIC_PARKED`, re-hide after a rebuild via `get_parked_knocked()`, and are
  freed when the road layout changes. Parked cars deform like traffic cars: the freeing
  hit's speed/striker footprint dents the spawned body, loose sliders dent on wall slides
  (`body_entered`), shoves and blasts (`receive_car_hit`) and gunfire
  (`receive_bullet_impact`), and a bullet hit on a still-parked slot swaps it to a frozen
  dented body at the same pose (`dent_parked_car`, hidden batch via `parked_car_hidden`,
  slot stays solid; capped by `MAX_DENTED_PARKED`) that goes live with its damage when
  rammed. Never let the visible car and the 2D blocker come from
  separate lists, and never place slots from a radial junction test alone.
- **The shipped map is generated with land and graph checks.** `generate_realistic_city.py`
  reserves parks/stadium/airport/circuit/ponds before district streets, rejects roads and
  floors that enter those grounds, clips road centerlines to the island and trims clipped
  ends by the asphalt half-width, rejects building perimeters sampled every ~550 px against
  roads, gives airfield pavement to `floors` instead of the traffic graph, and prunes street
  components that never join the main network. Keep those checks when adding a district or
  landmark; run `eyesore_audit/audit_island.py` plus the overlap/prop audits and
  `road_path_probe.gd` (expect one connected graph, 24/24 routes) before shipping. The
  legacy `generate_large_city.py` is not the shipped-map source.
- **Street elevation order.** Asphalt is flush with the ground (`ROAD_Y_BASE`,
  `GRASS_TOP + 2`, the 2px only clears the ground plane), block floor slabs sit level with
  it (`FLOOR_Y_BASE`), and sidewalks are the raised layer (`SIDE_TOP` = 26) with a curb
  skirt down to the roadway. Because a raised sidewalk would otherwise paint concrete
  across a junction mouth, `_build_sidewalks` gaps rows that lie over a crossing road's
  asphalt (`_sidewalk_row_keep`, fed by the ribbon pass's `maskers`/`grown` plus the
  `near_roads` same-grade corridor superset — the latter also catches an arm that starts
  inside a ring road without stamping a junction). The row
  test is a cheap per-row AABB rejection against the incident corridors; do **not**
  reintroduce a junction-disc radius prefilter. At a skewed crossing the offset strip
  enters the crossing corridor far beyond the disc, and the old prefilter left whole
  sidewalk blocks painted across the other road. Keep `CityLayout.SIDEWALK_GAP` small:
  the higher sidewalk only tucks under the asphalt lip by that amount, so a deep overlap
  would cover the outer road edge line. Scattered road sublevels (`ROAD_STACK_BUDGET`)
  stay well below the curb.
- **Sidewalk finish.** `sidewalk.gdshader` shades every raised slab (and tower
  roof caps with `show_joints=false`): world-space concrete grain, a broad **rough**
  specular lobe driven by low-frequency weathering + aggregate picks (`ROUGHNESS`
  stays ~0.68–0.90, never wet gloss), and transverse expansion joints that read as
  recessed grooves. The joint depth is fake geometry in the shader: a rounded dish
  derived from `UV2.y` tilts `NORMAL` toward the groove centre, contact AO darkens
  the bottom, and a chamfer lip catches a little light. `_flat_strip` (used only by
  sidewalks) packs the world-space **+along tangent** into `UV` so those wall
  normals point the right way on curved and rotated roads; the normal is built in
  world space and rotated by `VIEW_MATRIX` (the gameplay camera and the
  map editor's straight-down view see the same groove). Do not repurpose `UV` on `_flat_strip` meshes, and
  keep the tangent update if `_island_rows`/row generation changes.
- **Sidewalk corners are rounded curb returns.** The asphalt fillet pass
  (`_build_junction_fillets`) also builds the raised corner, because it already owns
  the curb-return geometry: `_corner_sidewalk_patch` takes the square bounded by both
  inner curb lines and both outer sidewalk edges, subtracts the asphalt `bite`
  (fillet arc at `fillet radius − SIDEWALK_GAP`, a 12 px tuck into the asphalt), and
  emits the concrete at `max(strip Y)+0.5` via `_flat_poly` plus an arc curb wall.
  The same pass returns per-road corner descriptors; `_build_sidewalks` trims strip
  rows that touch a bite (`_row_hits_bite`) so no square concrete covers the rounded
  asphalt corner, and the corner patch extends past the bite's own reach along each
  existing strip (`m1`/`m2`, computed from the bite points plus half the strip width
  and one sample step on top of the 90 px margin) to
  re-cover the whole rows the trim dropped — a bare 90 px margin left a full-width grass
  notch between the straight strip and the bulb that read as a disconnected sidewalk. The fillet also paves
  `CORNER_SEAM_OVERLAP` px into each host ribbon: the fillet legs and ribbon edges
  come from different sampling math and a subpixel crack used to flash grass along
  the seam. Keep the corner patch and trim driven by that same fillet pass (do not
  re-run junction math per sidewalk), and keep the patch inside the two strip bands
  (never over grass). `_junction_arms` must prove each leg against the authored centerline
  (`CORNER_ARM_CENTERLINE_TOL`), not merely a nearby road's corridor: a wide avenue 0.5–1.7k
  away used to create false corner bulbs over its lanes. Before pouring, the patch is also
  clipped against every **other** same-grade road corridor (the two host legs retain only the
  `bite` clip), and `_sidewalk_arc_curb` tests the resulting patch polygons so a trimmed bulb
  cannot leave a curb wall across a third road.
- **Sidewalk gaps use flat ribbon ends.** `_sidewalk_row_keep()` masks a strip against
  the incident crossing roads with `_marking_keep(..., flat_caps=true)`. A ribbon ends on
  a straight cross-section, so a T-junction stub that stops just past the crossing
  centerline must not be treated as a capsule: its semicircular end cap used to erase the
  crossing road's **far** sidewalk (a grass notch opposite the stub). The end-plane
  rejection lives in `_marking_keep` and is off by default, because paint masks want the
  deliberate capsule overlap where split roads meet end-to-end. Keep it on for sidewalk
  rows (and any new full-corridor test), and keep the near-side gap so the stub mouth still
  breaks the stub-facing sidewalk; the rounded corner bulbs then seal both corners.
- **Sidewalks carry an inset curb line.** `_flat_strip` can emit a thin `CURB_LINE_*`
  band parallel to the road-facing edge (30 px in from the curb, 8 px wide, lifted
  1.2 above the slab and below the pads) in the same sidewalk shader as the slab,
  with a darker pour, so it carries the same transverse section joints (same
  `joint_spacing` phase via UV2.y `along`) and world-space grain/cracks instead of
  a solid flat color. It is
  built in the same row loop and gated by the same `row_keep`, so the line stops
  exactly where the raised slab stops at a junction mouth. The line arrays are
  **compacted** (skipped rows append nothing), so the index bridge must check
  `line_prev_kept`; indexing the previous pair across a gap draws a long band over
  the intersection asphalt. The rounded corner bulbs continue the line with an offset
  arc (`_sidewalk_arc_line`, radius `rin − CURB_LINE_INSET`, only where the segment
  midpoint lies inside the real corner patch polygons) plus short straight runs along
  the host strips, matching the corner patch's along-strip margin so the arc and
  strip bands meet, with UV2.y running along the arc so the corner joints read at
  the same spacing. Tactile ramp pads sit above the line (`TACTILE_LIFT`), so the
  corner line only shows in the concrete between pads as a curb seam, not a stripe
  over the paving. Keep the line offsets driven by the same curb edge as the strip and
  do not widen `CURB_LINE_W`: it is a curb joint, not a lane marking.
- **Sidewalks carry an EXTREME-only worn dirt verge on the grass edge.** `_flat_strip` also emits
  a `DIRT_OUTLINE_*` band on the grass just outside the outer edge (~130 px wide,
  tucking 6 px under the slab lip, at grass level under floors/asphalt) in the same
  row loop and `row_keep` gating, so it stops at junction mouths and corner bites
  like the slab. The outer edge wobbles per row (`DIRT_OUTLINE_JITTER`), UV2.x carries
  across-verge 0→1 for `sidewalk_verge.gdshader` (packed-dirt lip breaking into patchy
  bare-soil islands, thin yellowed grass and hash-scattered leaf litter, with a noisy
  alpha-scissor outer edge that melts into the lawn), and the per-row vertex colours
  only carry a gentle tone wobble over that. Corner bulbs continue it
  along both outer edges (`_sidewalk_outer_dirt`, kept only against poured concrete).
  The mesh is only emitted when `QualitySettings.shader_detail >= 3`, and the plain
  `grass.gdshader` lawn below EXTREME is a clean lawn with no dry/dead patches, so
  lower tiers show no verge or wear at all. Skipped for grade-separated (bridge)
  sidewalks, which have no grass beside them.
- **Tactile paving is a brick-red dome band on every zebra landing.** After the
  crosswalk paint pass, `_build_tactile_paving` places a band at both ends of each
  zebra (`band = 0.62 × zebra depth`, `depth` clamped to ~0.9 m), on the owning road's
  sidewalk Y + `TACTILE_LIFT`. The surface is `tactile_paving.gdshader`'s truncated-dome
  relief (the old pads' bumps) in the reference's dusty brick red, so the tactile
  function is unchanged and every pad matches. A landing whose base rectangle reaches
  into a rounded curb return is
  **replaced by an arc band on that return** (`_tactile_corner_band`): it rides the same
  fillet circle and `a0`/`sweep` the raised corner bulb was built on, from
  `rin − 1` px inward by `depth`, and is kept quad-by-quad only where its midpoint lies
  inside the poured corner `patches` **and** the concrete still covers 1.5× the pad depth
  inward. If fewer than three-fifths of the quads survive that test (the bulb was mostly
  clipped by a live lane), the arc is dropped entirely rather than left floating over the
  road; there is deliberately no "patches empty" fallback. UV2 is (distance in from the curb, arc length) with **one
  along coordinate per arc angle shared by both edges**: using each vertex's own radius
  sheared the grid (the rows ended a full dome pitch apart near the end of the arc) and
  rendered every dome as an ellipse, so keep the rows radial. The band is poured once per
  corner because both landings of one corner resolve to the same arc. A landing clear of a
  corner keeps a
  straight rectangle (across/along UV2 from `_tactile_pad`). The corner descriptors carry
  `cc`/`rin`/`a0`/`sweep`/`y`/`patches` for this (see `_corner_sidewalk_patch`); do not
  re-derive the corner geometry. Auto zebras carry public `road` / `junction` indices
  (set in `city.gd`); manual zebras fall back to the nearest centerline, and only those
  still use the old slide-outward rectangle fallback. Pads are visual only (no collision,
  no pedestrian or traffic involvement).
- **Block floor slabs are clipped to the road corridors.** `floors` are authored as
  block-sized rectangles on a city grid, and a diagonal avenue can slice straight
  through them. Because a stackable floor (`FLOOR_Y_BASE + FLOOR_Y_STEP * i`) can rise
  above the lowest road sublevels, an unclipped slab paints concrete over live asphalt.
  `_build_floors` now differences every slab against `_road_clip_corridors()` (one
  asphalt corridor polygon per road, offset to the ribbon edges), skipping roads whose
  ribbon Y is above the slab (depth already covers those). Floors also get a minimum
  visual corner radius (`FLOOR_CORNER_VISUAL_MIN`, 160 px) so a 60 px authored block
  corner no longer reads as a hard point at the gameplay camera. Keep the clipping in the
  floor pass, not per prop: floors rebuild only on layout changes.
- **Floor slabs are detailed concrete brick, not flat fills.** `_build_floors` pours every
  slab (tinted or not) with the shared `floor_pavers.gdshader` (running-bond paver courses
  with recessed mortar joints plus the sidewalk's grain/stain/crack/pit/leaf/sheen stack and
  height-derived normal, with the same `detail_level` cheap/Extreme paths). The per-floor map
  colour rides as vertex COLOR on that one material — untinted slabs emit the concrete-pour
  tone, tinted slabs their `Color.html` tone — so all 600+ slabs still merge into a single
  bucket instead of one draw call each. A 4-point (rect, possibly rotated) slab lays its
  paver rows parallel to its own top/bottom edge (authored points[0]→points[1], carried per
  vertex in UV.x so every clipped piece of one slab shares it); custom outlines stay
  world-aligned. Do not route tinted slabs back through the flat
  `_cmat` pour: that read as solid white/grey next to the detailed sidewalks.
- **Building height scale.** `city_3d.gd` multiplies every tower's map-authored
  `height` by `BUILDING_HEIGHT_SCALE` (currently 2.5) in `_build_towers`, for both
  box and outline (`_build_custom_tower`) buildings. The 2D footprints have no height,
  and the 3D colliders / roof slabs / AC units all derive from the scaled `h`, so the
  data stays map-authored while the visuals get taller. The editor's building-height
  slider and the `add_building` / `add_building_poly` clamps allow up to 1,200 authored
  height units so the generator's downtown core can be reproduced. Change the constant,
  not each height in the JSON, to retune the skyline.
- **Pedestrians follow the road frame.** `pedestrians.gd` builds routes from the cached
  `City.get_road_frame()` and derives the sidewalk center with the exact `city_3d.gd`
  formula (`width/2 + SIDEWALK_GAP + sidewalk_w*1.25/2`). Zebras are matched to a road by
  projection plus tangent alignment; junction asphalt becomes a `blocks` arc range so
  walkers turn back instead of walking across a gapped sidewalk, unless a matched zebra
  (or one just inside the block) lets them cross. Junction arc positions are resolved
  through the route's AABB grown by the 180px hit threshold — never by projecting every
  route against every junction (Detroit is ~2.3k polylines x 1560 junctions and that
  quadratic pass dominated load; the prefilter is exact because a farther junction cannot
  pass the distance test). **Keep-right invariant:** walkers spread
  over both strips, but `side` always equals `dir_sign` (each sidewalk is one-way, travelling
  along its own tangent). Within its strip each walker also keeps to its own right half (per-spawn `_lane`, 6–30% of the strip width outward), so same-direction walkers spread instead of single-filing the centerline. Turning back is therefore a crossing to the other strip (at a
  zebra, the road end or the junction curb), never a U-turn in place; `_advance_cross()`
  flips both, and the only exception is a one-sided (`left`/`right`) road, which has no
  opposite strip and paces its single sidewalk. Do not hard-code sidewalk offsets or
  re-sample road curves in pedestrian code: edit the frame builder and both visuals and
  walkers follow. **Spawn spots are building-weighted.** `_build_spots()` indexes each
  building's footprint AABB into a coarse grid (`BLD_CELL`) and stores a static
  `spawn_weight` per spot from its distance to the nearest AABB: `building_density_max`
  (4.0) at a wall, easing to `building_density_min` (0.2) at `building_density_reach`
  (3000 px) and beyond. `_sample_spot()` picks candidates by cumulative weight (binary
  search), so recycled walkers cluster on sidewalks beside buildings while empty
  blocks/park/coast get only occasional walkers. Keep the weight on the spot (built once
  per map change, not per spawn) and keep the fleet size on `_desired_count()` — density
  is a where-to-place bias, not a population bump. Custom-outline buildings use their
  saved world `points` AABB; rect buildings use `pos`/`size`.
- **AI traffic yields to walkers at crossings.** Walkers have no physics body, so without
  this a car drives straight through them. `pedestrian.gd.crossing_segment()` hands the
  fixed curb-to-curb line a walker is waiting at / walking (empty while it just paces the
  sidewalk), and `pedestrians.gd` exposes the active lines as a 10 Hz `crossing_walkers()`
  feed (the line is static for the whole wait + cross, so the cache never lags anyone's
  path). `traffic.gd.crosswalk_speed_limit()` caps a car with the same constant-decel
  curve as a junction yield (`sqrt(2 * BRAKE_DECEL * room)`) after a route-tangent guard
  plus a ray/segment test: the car stops with its nose `PED_STOP_MARGIN` behind the line
  (the painted stop bar, not the zebra paint), and a car on the *cross* street straight
  through a junction is not caught by the other road's zebra. `car.gd._turn_physics` also
  holds a Bezier arc when a walker in the feed is within the nose + `PED_CROSS_CLEAR` of
  the arc's next pose — without arming `_turn_block_t`, so a slow cross never aborts the
  turn. Keep the yield as a speed cap (not a hard stop/teleport), and keep the segment
  line as the stop target rather than the moving walker node.
- **Walkers dodge fast cars they can see, and step around slow/stopped ones.** Cars have no pedestrian collision, so a
  player-driven car aimed at a sidewalk would otherwise pass through the walker. Each
  walker throttles a traffic scan (`DODGE_SCAN_HZ`, staggered per spawn) over
  `pedestrians.gd`'s `threat_cars()` feed (fast cars only, refreshed with the 10 Hz crossing
  feed; the car position is read live from the node so the cache never lags a pass). A
  threat must sit inside the body/head FOV (`_face + _look_yaw`, `DODGE_FOV_COS`) and be on
  a collision course: predicted closest approach inside `DODGE_HORIZON` with a miss distance
  under the car's swept half-width + `PED_CLEAR_RADIUS` + `DODGE_MARGIN`. The walker then
  enters `STATE_DODGE`: an eased sideways dash (`DODGE_SPEED_MULT`, clamped by the time
  left) to the side of the path it already stands on (its own sidewalk when dead centre),
  preferring a destination `dodge_spot_clear()` says is on land, outside a building AABB
  and not inside a car, then a short return dash projected back onto the nearest sidewalk.
  `DODGE_COOLDOWN` stops stutter. Fights (`STATE_SHOOT`/`STATE_BRAWL`) skip the scan; a dodge clears any crossing
  plan and resumes walk/flee/queued reaction through `_resume_walk_after_cross()`. Keep the
  check predictive (time to closest approach), not a plain distance: ordinary traffic is on
  the road and must not make sidewalks twitchy. Slow, stopped and parked cars never
  trigger the dodge, so walkers also run a throttled (`AVOID_SCAN_HZ`) oriented-box
  query (`pedestrians.gd car_block_at()`: live traffic + loose knocked cars + the indexed
  static curb rows minus the knocked set, plus the on-foot player as a small
  square footprint — skipped while riding, since the ridden car's own footprint
  already covers the driver) ahead of their path and ease a lateral sidestep
  around the blocker instead of clipping through it: along-sidewalk `_avoid_lat` while
  walking/fleeing (outward preferred, hold when both sides are blocked, but a
  `SIDEWALK_HOLD_TIMEOUT` 3 s hold crosses to the opposite strip via `_reverse()`
  instead of freezing forever — a static car/player would otherwise pin walk state
  with moving 0; fleeing walkers push through after `FLEE_HOLD_TIMEOUT` 1.2 s rather
  than reversing toward the threat), a wait at the curb
  while a car or the player stands on the zebra (`CROSS_WAIT_MAX` before skirting), and a road-axis bulge
  mid-cross that passes behind a moving car. The player is a point obstacle, so it gets
  its own dip shaping (`_pick_player_avoid`, `PLAYER_AVOID_*`): a smaller 170 px width, the
  bypass side picked away from the player measured at the walker's feet (the 650 px-ahead
  probe can already sit past them), the committed line re-verified geometrically at the
  player's own position each scan, and a slope-limited lateral rate (`PLAYER_AVOID_SLOPE`)
  so the walker keeps ~89% of its forward speed through the pass — a full-rate step would
  eat the whole frame budget laterally and draw the sharp in-place corners. Only a player
  already at the feet (`PLAYER_AVOID_URGENT_DIST`) keeps the full car rate. The bypass side is committed once per
  encounter and kept until the path is clear for `AVOID_CLEAR_SCANS` consecutive scans —
  re-picking the side every scan zigzagged once the walker had stepped aside. Release
  needs the whole lookahead span clear (`_avoid_span_clear` samples the strip, not just
  the far probe): releasing on one probe weaves back into a long/diagonal blocker that is
  still alongside, and the release/recapture switching then starves forward motion through
  the constant-speed tradeoff below, pacing the walker in place. A recapture within
  `AVOID_SIDE_MEMORY` retries the previous side first (both candidates still validated).
  The detour
  holds total speed constant (lateral motion trades against forward progress, capped at
  the walk/flee/cross speed), the crossing bulge peaks at the car's own position with a
  width sized from its real extents (`_cross_bump_c/_cross_bump_w`, plus `AVOID_SLACK`
  body clearance) instead of a fixed mid-cross peak, and a crossing walker faces its
  actual bulge direction while skirting. The bulge half-width also widens to hold
  `AVOID_MAX_SLOPE`, so a big sidestep becomes a long lazy S rather than a sharp V
  (a smoothstep fade over the last stretch absorbs any leftover landing offset).
  Keep the query throttled and the offset eased; do not teleport the walker or give it a physics body.
- **Pedestrian head look-at is a scored attention system.** `pedestrian_interest.gd`
  (`PedestrianInterest`, one per `pedestrians.gd`) answers "what nearby thing is most
  interesting?" for a walker whose gaze timer expired. The static side is a coarse grid of
  buildings (aimed at the nearest wall point, not the footprint center) and `floors` slabs
  ("empty spaces": plazas / unfilled blocks); the dynamic side is a fleet-wide
  `traffic.traffic_cars()` re-scan every `CAR_REFRESH` (0.4 s), so a walker's decision is
  one grid query plus a short car loop instead of a per-ped city walk. Kinds are ranked
  crash > off-road > moving car > building > open space, multiplied by distance falloff,
  motion and how far the target sits outside the walker's facing cone. Off-road detection
  is a `City.road_at()` point query, but it runs *only* for cars that already look abnormal
  (crashed, driver down, damaged, claimed or player-driven): rail traffic is always on the
  asphalt, and testing the whole fleet would walk the road polylines every refresh. A car
  candidate carries its node, so `pedestrian.gd` re-reads the live pose each frame and
  tracks the pass (with `look_lead_time`). The head is clamped to `head_look_max_yaw`
  (narrowed by `HEAD_WALK_YAW_SCALE` while walking) and eased with `head_look_rate`;
  standing walkers also swivel the torso by up to `body_look_max_yaw`, so they can face a
  wreck without walking backwards. Do not rotate `_body_pivot` from the gaze while
  `activity` is high: the body must stay on the sidewalk tangent and only the head turns.
  The pre-existing `head_scan_amp` sine stays as an idle underneath the target gaze.
  **The player is a live candidate.** `PedestrianInterest.setup()` also receives the player
  node; every sample includes its actual pose, worth `W_PLAYER` (a glance, above normal
  traffic) and `W_PLAYER_ARMED` (above a wreck) while `player.gd.my_weapon != "nothing"`.
  An armed player is scored even outside the walker's facing cone, so a walker will turn
  toward a drawn gun behind it. `pedestrian.gd` keeps that gaze sticky: while the target is
  a `player_armed` and the weapon stays out, the hold is continuously refreshed (and the
  walking head range opens to the full `head_look_max_yaw`); lowering the weapon or entering
  a car demotes it to an ordinary `player` glance. The player node is skipped entirely while
  driving because it is hidden and parked on the car.
  **Gunshots are answered according to bravery.** Each walker rolls a bravery tier per spawn
  (`pedestrian.gd._roll_bravery`: LOW 35 %, MED 45 %, HIGH 20 %). `player.gd._fire_bullet()`
  (pistol / AK only, not dynamite) calls
  `SceneTree.call_group("pedestrian_manager", "hear_gunshot", origin, dir)`; `pedestrians.gd`
  (added to that group) fans it out. A walker inside `GUN_HEAR_DIST`, or on the shot flight
  line within `GUN_TARGET_RADIUS` out to `GUN_TARGET_DIST`, reacts by tier:
  - **LOW** and **MED** always run. Running is `STATE_FLEE`: a few seconds of
    `FLEE_SPEED_MULT_*` movement along the sidewalk away from the shot. The escape direction
    is picked once when the run starts (with `FLEE_DIRECTION_DEADZONE` hysteresis, so a shooter
    beside the road cannot flip it), and further shots during the burst only extend the timer —
    they never re-pick the direction or cancel an in-progress curb wait/cross (`STATE_WAIT` /
    `STATE_CROSS` finish, then `_resume_walk_after_cross` starts the run). At a junction corner
    the walker **crosses the side street on its zebra and keeps running along the same road**
    (`_flee_cross_side_street`, fed by each route's `links`: the side-street zebras recorded per
    junction by `pedestrians.gd._add_links`), staying on its own sidewalk and heading (a panic
    cross keeps `dir_sign` and reports the side street's tangent to the traffic yield guard, so
    that street's cars brake). Only a road end or a corner whose side street carries no zebra
    (an unsignalized/narrow street) **holds the corner in `STATE_FLEE`** until the timer
    expires, rather than ending the run and handing itself back to the crossing logic:
    shot-by-shot re-panic used to restart the run into the same crosswalk, producing the
    back-and-forth stutter. It is the one deliberate exception to keep-right (`dir_sign` may
    differ from `side` while fleeing); `_end_flee()` restores `dir_sign = side`, and a panic
    that expires mid-cross restores it on landing.
    `crossing_segment()` reports the active crossing (a normal zebra or a panic side-street
    cross) so traffic yields, and nothing while just running.
  - **HIGH** never flees. `hear_gunshot()` calls `retaliate(player, true)` on every HIGH walker
    within `GUN_RETALIATE_DIST` (capped by `GUN_RETALIATE_MAX` as a fairness limit); a walker
    that cannot answer (mid-crossing, or beyond that range) holds its ground and looks at the
    noise instead of running. `pedestrian.gd.retaliate()` enters `STATE_SHOOT`: the walker
    stops, turns the torso on the player, hides its normal hands, shows the shared
    `arms-pistol.svg` pose and fires `Bullet2D`s flagged `hostile` from the muzzle with a
    tight spread (4.2°) aimed at the player's pose from `shoot_aim_lag` (0.2 s) ago rather
    than a lead, so a player who keeps strafing walks out of the line. A persistent HIGH
    shooter has no hostility timeout: it fights
    until it dies or the player stays out of `shoot_range` (that escape is its "victory").
    NPC rounds call `harm()` + screen shake on the player.
  **Drawn weapons scare without a shot.** `pedestrians.gd` caches an `armed_threats()`
  feed at the crossing-feed cadence (the on-foot player while `my_weapon != "nothing"` —
  pistol / AK / dynamite, never fists — plus every hostile NPC with its pistol out, with
  facing from `player.facing_dir()` / `pedestrian.threat_dir()`). Each LOW/MED walker runs a
  throttled (`WEAPON_SCARE_SCAN_HZ`) `_scan_weapon_scare()`: LOW bolts when it spots a threat
  inside `WEAPON_SPOT_DIST` within its body/head FOV with a clear layer-1 ray (walls/cars
  block it, like a punch); MED bolts when a threat's facing falls inside `WEAPON_AIM_COS`
  of the walker inside `WEAPON_AIM_DIST` with a clear ray, regardless of which way the walker
  faces. HIGH never scares. Both reuse `panic_from()`, so mid-crossing walkers queue the run
  for the far curb, brawls break like they do for gunfire, and a visible weapon extends a run.
  **Fist combat and health.** Every walker has `max_health` (10) and is punchable/shootable.
  `player.gd._throw_punch()` scans the forward melee cone (`punch_hit_range`, `PUNCH_ARC_DOT`)
  for the closest pedestrian and calls `receive_punch()`; bullets segment-test the whole
  `pedestrians` group in `bullet.gd._pedestrian_hit()` (bullets cannot raycast a bodyless
  walker) and call `receive_bullet()` with the round damage. Bravery decides the answer:
  LOW flees from both; MED flees from gunfire but stands and brawls (`STATE_BRAWL`, a standing
  fist fight that jabs the player inside `brawl_range`) when merely punched; HIGH brawls when
  punched and shoots when shot at, and never flees. Below `low_health_frac` (30 %) a walker
  loses one bravery point (MED → LOW, which abandons a brawl and runs); HIGH never loses nerve.
  At zero health the walker removes itself from the `pedestrians` group, puffs a short
  `CrashFX` burst and frees itself (pops out immediately, no shrinking animation). Every damage tick also
  calls `BloodFX.spawn()` at the walker's feet (see `blood_fx.gd`), scaled by the damage
  dealt, with the round/punch direction feeding the spray. Do not add a physics
  body to make them shootable.
  **Soft collision with the player.** Walkers still have no physics body: `player.gd`
  resolves the on-foot overlap positionally each physics tick (`_resolve_pedestrian_soft`),
  splitting the separation 30 % player / 70 % walker. The walker's share arrives via
  `pedestrian.gd apply_shove()` as a decaying `_shove` offset on top of the route/crossing/
  dodge pose (validated by `pedestrians.gd soft_spot_clear`, walls + water only, so the
  player itself never vetoes the push); the player's share moves the body directly, so a
  crowd both gives way and can nudge a standing player. Walkers repel each other the same
  way: `pedestrians.gd _resolve_actor_soft()` splits each overlapping ped-ped pair 50/50
  through `apply_shove`, so converging routes / zebra crowds / flee bursts cannot stack
  bodies (player-vs-ped stays in `player.gd`).
- **Rebuilds are signal-driven.** Any layout mutation must end with
  `City._notify_changed()`; `city_3d.gd` rebuilds deferred. Material caches are
  intentionally kept across rebuilds. **Prop-only edits are the exception:** they must call
  `_notify_props_changed()` (not `_notify_changed()`), which emits the narrow
  `props_changed` signal. `city_3d.gd` then rebuilds only its batched `Props` node and
  `traffic.gd` / `pedestrians.gd` ignore the edit. Props have no road/median/footprint
  geometry, so routing them through `map_changed` made every plant/rotate/erase re-run the
  whole road-ribbon pass (seconds on the default island) plus both route graphs. Add new
  prop mutators to the `_notify_props_changed()` path, and any new listener that only cares
  about roads to `map_changed`.
- **The first build is staged, and the title screen waits for it.** `city_3d.gd._try_build()`
  is a coroutine: the ribbon/fillet/sidewalk/median/crosswalk loops call `await _build_pump()`
  at their natural boundaries (yield after `BUILD_FRAME_BUDGET_MS`) and report
  `build_progress(ratio, label)`; `build_finished` fires when the last pass lands. A
  `_building` guard stops `_process` and a mid-build `map_changed` from starting a second
  pass (`_build_again` queues one more). `title_screen.gd` instantiates `main.tscn` under the
  tree root while keeping its own UI in a high `CanvasLayer` (so the player's `Camera2D` and
  the 3D sky cannot show through) and only adopts it as `tree.current_scene` after `main.gd`
  emits `game_ready` (city + traffic + pedestrians ready). Do not switch scenes as soon as
  the packed scene loads, and do not drop the progress signals: that reintroduces the
  empty-sky flash and the frozen loading window.
- **Load-time queries use spatial indexes.** `City.get_road_frame()` builds one
  `build_segment_index()` (packed segment endpoints, a 2000px `SEG_CELL` point-query grid
  and a finer 700px `CROSS_CELL` crossing-pair grid) and every
  junction/crosswalk/median query goes through `_project_roads_at()` or the same grid —
  never a per-junction walk of every road polyline (that was quadratic and dominated the
  frame build). The crossing search uses `cross_grid`/`CROSS_CELL`; a dense 2000px cell
  proposed ~3M segment pairs, while the 700px grid cuts that by roughly an order of
  magnitude (both segments of a crossing are inserted into every cell their AABB touches,
  so they always share the cell that contains the crossing). `_project_roads_at()` culls
  each candidate segment against its own AABB before the native closest-point call — a
  2000px cell holds hundreds of segments but only a few within `reach`.
  `_junction_arm_count()` queries that index with `JUNCTION_ARM_CENTERLINE_TOL` (25px):
  only authored centerlines through the stamped crossing are arms; a road whose asphalt
  merely grazes the disc is not. This keeps genuine two-end continuation bends from becoming
  fake intersections. Keep it in sync with `city_3d.gd`'s `CORNER_ARM_CENTERLINE_TOL`.
  `get_road_polylines()` also caches cumulative arclength (`cum`) per road so arc
  positions come from one nearby segment. In `city_3d.gd`, paint/curb masks use
  `_build_paint_chunks()`'s per-road chunk AABB grid + `PAINT_CHUNK_CELL`; do not go back to
  scanning every chunk/segment per mask call. `_dist2_point_to_chunks()` skips a chunk
  when its true AABB distance is already farther than the best segment found (do not grow
  the box by `reach` first — that almost never skipped), and returns early once the point
  is inside the other corridor because `_marking_keep()` would return 0 anyway.
  `_collect_mask_roads()` performs the incident-road AABB rejection once per row (margin
  covers the paint/curb offsets) instead of three times inside `_marking_keep()`. The curb
  mask may skip its exact test when the
  edge mask is 1.0: the curb sits `EDGE_INSET` farther out, so it cannot be inside asphalt
  that is already `EDGE_MASK_FADE` away. Keep the mask path a *native-call* path: inlining
  closest-point-on-segment in GDScript measured 3.3x slower than
  `Geometry2D.get_closest_point_to_segment`, so reduce calls/candidates instead of replacing
  the helper. Likewise, emit packed-array indices with direct `append()` calls; a
  six-element `append_array([...])` allocates a throwaway Array and measured ~3.7x slower in
  the per-row builders (`_ribbon`, `_curb_from_rows`, `_flat_strip`, median skirts).
- **The map editor draws only what is on screen.** Custom `_draw()` commands are not
  culled individually, so `map_editor.gd._draw()` builds a `_view_world_rect()` and rejects
  off-screen buildings, floors, props, roads and crosswalks itself; props are skipped
  entirely once they are sub-pixel. Without this the shipped island submits ~14k overlay
  draw commands per frame and the editor runs at single-digit FPS. The in-progress road
  ghost is a preview only: it is sampled at `_road_preview_step()` so it never exceeds
  `ROAD_PREVIEW_MAX_SAMPLES`, because Godot ear-clips each translucent ribbon fill every
  frame (O(n²) in the sample count). `city.add_road()` still receives the raw control
  points and builds the placed road at the normal 60px step. Hover/erase/crosswalk-snap
  queries use `City.get_road_polylines_cached()` (sampled centerlines + per-road AABBs,
  invalidated by the `_notify_changed()` layout signature); do not resample every road in
  `road_at()`, `nearest_road_frame()` or the overlay again. Ribbon fills are pre-tested
  with `Geometry2D.triangulate_polygon()` so a folded ghost drops the fill instead of
  spamming triangulation errors.
- **The pause menu freezes, blurs and maps the same city data.** `pause_menu.gd` sets
  `SceneTree.paused` and runs with `PROCESS_MODE_ALWAYS`; it parks playing audio streams
  (`stream_paused`) because a tree pause does not stop playback, clears the touch
  layer's held-stick state (`reset_input()`) and hides the CanvasLayer-10 touch controls
  (they sit above the HUD), and the title screen disables it
  (`set_enabled(false)`) while its loading gate owns the screen. It also refuses to pause
  unless the game scene is `current_scene`, so a focus loss during the title's 0.45 s
  hand-over fade cannot freeze that tween, and it stays disabled while the runtime map
  editor is active (`_editor_active()`), because Esc then belongs to the editor. The
  backdrop is a full-screen
  `pause_blur.gdshader` ColorRect sampling `hint_screen_texture`; `blur_amount` is the 0→1
  clear-to-blur animation and the radius comes from `QualitySettings.shader_detail`.
  `pause_map.gd` draws the same cached city data as the minimap, shares its clipping in
  `map_sketch.gd`, and only redraws on interaction (the game is paused). Waypoint routes
  come from `road_path.gd`, which builds a key-point graph from `City.get_road_frame()`
  (shared junction nodes, road endpoints and endpoint attachments; arclength edges carry
  their road context so `_append_slice()` can resample the curve) and runs a binary-heap A*
  with a Euclidean heuristic. It builds a private segment index for that graph pass and
  drops it afterwards — do not retain that grid in the shared frame (209k segments on
  Detroit). The goal is snapped to the nearest centerline **in the start point's connected
  component**, so an off-road or across-water waypoint ends at the closest reachable street
  access. Do not re-plan per frame: the menu only re-queues after the player leaves the
  drawn path or a map edit lands, which keeps the 20 Hz minimap route mirror cheap. Both
  maps clip their own `_draw()` to the panel (`map_sketch.gd`) because `clip_contents` does
  not clip a control's own drawing.
- **Junction turns are slow Bezier arcs, planned on approach.** `traffic.junction_speed_limit()`
  rolls the car's left/right/straight choice once (`_roll_turn`) while it is still up to
  `turn_plan_dist` away and stores it in `car._turn_plan`; the same speed limit brakes the car
  to `turn_speed` by the junction entry. The plan also stores an entry lead from the *crossing*
  road's half-width (its width sets the median gap/box edge on the old road).
  `car._check_junction()` commits at that lead + `turn_entry_pad` (just outside the asphalt)
  by calling `traffic.execute_turn()` → `car.begin_turn_arc()`. The exit lead uses the *old*
  road's half-width (how far the box extends along the new road). The car then follows a
  quadratic Bezier
  from its current pose into the new road's legal lane, heading always tangent to the path,
  and hands back to the new rail exactly at the end pose (`_finish_turn_arc`). Do not go back
  to switching rails at cruise speed and pivoting in place: that read as a sideways slide.
  `car._turn_physics()` probes each step with `test_move()` and stops for anything on the arc;
  a blocked arc is abandoned after `turn_block_timeout` (re-projected onto the old road, no
  teleport) so one obstacle cannot gridlock a junction. `traffic._switch_route_continuous()`
  is now only for split-road seams/route links: it projects the car onto the target road and
  passes its current lateral offset plus the legal lane target to `car.switch_route()`, which
  sweeps at `TURN_MERGE_RATE` / `TURN_ALIGN_RATE`. Never re-seat a turning car at the
  junction's precomputed `s`: that snapped it backwards and across the box (cars visibly
  vanished on one side and reappeared on the other). Lane offsets are measured on the raw
  route-frame right axis `(-tangent.y, tangent.x)` that `car._pose_at()` uses; only the
  legal sign depends on travel direction.
- **AI cars swerve on the driven-car physics.** On its rails, an AI car runs a throttled
  (`SWERVE_TICK`) prediction pass over every nearby car's current heading and velocity
  (`_swerve_find_threat`): it tests the pair as two oriented boxes at the closest-approach
  instant. AI-vs-AI keeps the conservative `SWERVE_HORIZON` and the original follow-the-leader
  brake deferral (`SWERVE_BRAKE_FRACTION` of `BRAKE_DECEL`). Threats from the player's own car
  (`is_claimed()`, so driven or parked) are detected out to the longer `SWERVE_DETECT_HORIZON`
  and only defer to braking when they are genuinely being followed (ahead and travelling the
  same way); oncoming, crossing and rear-end player threats swerve immediately, because
  braking cannot shed a car the forward gap keeper never sees. `_swerve_pick_offset` samples
  the drivable band from `traffic.swerve_bounds()` plus the legal lane centres
  (`legal_lane_offsets()`) and keeps the candidate the prediction says is clear
  (`_swerve_clearance`, which blends the lateral move over `SWERVE_MANEUVER_TIME` instead of
  teleporting sideways). For a player threat clearance is validated out to its own time to
  collision and weighted above the shortest move; if nothing fully clears an imminent hit the
  roomiest line is taken as a best effort instead of holding the lane. AI-vs-AI keeps the old
  nearest-clear-line choice so ordinary traffic does not start dodging every predicted curve
  convergence. The band keeps two-way swerves on their own side of the centre line and off a
  raised median, but is **not** limited to lane centres: a narrow street can still nudge
  toward the shoulder.
  `_begin_swerve` then hands the car to `_drive_step` — the exact steering-velocity + tire-grip
  model a player-driven car uses. `_swerve_steer_to` is a pure-pursuit controller toward the
  escape line (`SWERVE_STEER_GAIN`, plus a `SWERVE_BOUND_GAIN` correction if inertia overshoots
  the band) and throttle comes from a speed error (`SWERVE_THROTTLE_GAIN`). While off-rails,
  `_sync_rail_shadow` keeps `_s`/`_lane_offset` tracking the physical pose so other cars'
  scans, the gap keeper and junction queries see the real car; `get_crash_velocity()` reports
  the driven velocity. The escape line is held for `SWERVE_HOLD` after the threat clears, then
  the car steers back to `_base_lane` and `_swerve_rerail` rejoins the rails only within
  `SWERVE_RAIL_TOL`/`SWERVE_ALIGN_TOL` (absorbing the pose, no lateral teleport); a
  `SWERVE_MAX_TIME` safety valve prevents an off-rail car getting stuck. Do not go back to
  interpolating `_lane_offset` directly: that read as a robotic sideways slide. Do not arm it
  inside turn arcs, crash slides or the post-hit upset — `_tick_swerve` is called only on the
  plain rail path — and no new swerve starts within `SWERVE_NO_JUNCTION_DIST` of a junction box,
  where a stopped queue is expected and `junction_speed_limit` owns the right-of-way braking.
  The scans iterate `traffic.traffic_cars()` (the manager's cached fleet list, refreshed
  after each spawn/relocate pass) and use `hitbox_half()` (cached extents) — do not
  reintroduce per-scan `get_children()`/`is_in_group()` walks or per-call texture-size
  queries. `_swerve_clearance`/`_swerve_snapshot` take one fleet snapshot per decision
  instead of re-asking every car at each of its five sample instants.
  **T-bone escape is a speed-up, not a swerve.** A predicted crossing conflict
  (`_swerve_find_threat` sets `tbone` when the two headings are more than ~60° apart) is a
  side hit: a lateral swerve cannot clear a car aimed across the body, but accelerating
  along the threatened car's own rail can. `_tick_swerve` therefore asks
  `_tbone_boost_clears` first, and if the whole-fleet clearance test says the faster rail
  path (from the current speed up to `_speed * TBONE_BOOST_SPEED_SCALE` at `TBONE_BOOST_ACCEL`)
  clears every car by `SWERVE_MARGIN` and beats coasting by `TBONE_CLEAR_GAIN`, it arms
  `_tbone_boost` (`TBONE_BOOST_TIME`) and returns without swerving. The boost lives in the
  rail speed step: while the timer runs and the gap keeper is at cruise, it overrides the
  `junction_speed_limit` (which would otherwise brake into the hit) up to the boosted
  target, at `TBONE_BOOST_ACCEL`; the crosswalk yield still caps it, and a leader ahead
  (`gap_target < _speed`) blocks the burst entirely. It may arm from a standstill (a car
  waiting at a junction with a player car bearing down on its flank), which is the main
  scenario; `_tbone_boost_clears` simulates the real acceleration ramp, so a striker that is
  already inside the lane is rejected and the normal swerve path runs. `_begin_swerve` and
  `_reset_swerve` clear the timer; it decays every physics frame, not on the 10 Hz scan.
- **F/CAR entry runs to the door side.** `player.gd.try_enter_car()` still boards
  immediately when the player is already hugging a car (`car.can_enter_from()`), but with no
  car at hugging range it scans `traffic_cars` for the nearest car whose `can_be_entered()`
  passes, inside `auto_enter_radius_frac` (0.4) of `render_distance_radius()` (the traffic
  culler's half-diagonal + 500 px). It locks the nearest local-Y side at press time, then
  **runs** (`sprint_mult`) toward `car.get_enter_side_point()` (body-side point at
  `ENTER_STAND_OFFSET`), probing ahead with `test_move()` and trying an ascending detour fan
  with a short side commitment (`AUTO_ENTER_AVOID_HOLD`) plus a stall flip, and boards on
  arrival. Movement keys already held do not cancel; a fresh movement press, `_hit_stun`, a
  dead/fast/unenterable car, or a second `F`/`CAR` press does. Keep `ENTER_STAND_OFFSET`
  inside `can_enter_from()`'s side band so the hand-off is a clean board (the side stance is
  the hook for a future entering animation); do not hard-code car half-extents in the player. Curb-parked slots are not traffic cars: hugging one opens the hijack minigame instead (`City.parked_can_enter_from()` gate, `steal_parked_car()` + `Traffic.spawn_stolen_car()` + `Player.enter_car()` on success), far slots get the same door-side auto-run (`City.parked_enter_side_point()`), and the minigame owns `Esc`/clicks while up.
- **Driven cars steer with yaw velocity.** `car.gd._drive_physics` must not write `rotation`
  straight from steer input. It keeps a signed steering yaw rate (`_steer_vel`,
  `DRIVE_STEER_ACCEL` / `DRIVE_STEER_DECEL`) and a world-space velocity
  (`_drive_speed` + `_knock`): the body rotates first, then tire grip (`DRIVE_TIRE_GRIP`,
  `_drive_grip_scale`) pulls the velocity toward the nose at a finite lateral rate. Asking
  for more yaw than the tires can hold makes the car drift, and at speed on full lock it
  spins out; the self-align term straightens it when the wheel is released. Keep the
  velocity in world space while changing this model — rotating it with the body removes the
  slip/spin state — and leave the AI rail/Bezier movement untouched (the evasive swerve is the
  one deliberate exception: it calls the same `_drive_step` while off-rails).
- **Crash damage also hurts the driver.** `car.gd._register_impact` (the single dent path,
  reached from `receive_crash_impulse` for wall and car-to-car hits) calls
  `player.gd.receive_car_crash(impact, contact)` whenever `driver != null`, and
  `receive_bullet_impact` does the same when a round's path crosses the cabin of a
  player-driven car (`_shot_could_hit_driver`; a parked claimed car has no driver and is
  skipped). The player method gates on its own short `car_crash_hurt_cooldown` (the resolver
  can fire on consecutive contact frames) and deals 1-3 HP scaled by `car_crash_hurt_ref`, so
  the same wall at full throttle costs more than a parking-lot nudge. Keep the injury on
  the player side (cooldown + severity + `harm()` blood/red-flash/death handling), not in
  the car, and keep AI cars unaffected. This also makes a rider vulnerable to hostile
  gunfire: while riding, the player Hurtbox is off, so a cabin shot reaches the car first.
- **Coordinates.** 2D `(x, y)` maps to 3D `(x, z)`; 3D `y` is height. The follow camera
  is always straight down and north-up, on foot and in a car alike (the old driving tilt
  and yaw-behind-the-car are retired), so the 2D and 3D views are pixel-aligned across the
  whole screen. Mouse aim still goes through `City3D.screen_aim_vector()` (un-projects the
  mouse and viewport-centre screen points onto the ground and subtracts them) instead of
  `screen offset / zoom`, because the perspective camera foreshortens the ground away from
  screen centre. The runtime map editor relies on the same top-down view because its
  overlay is 2D and must stay pixel-aligned with the city. Do not re-add a driving tilt or
  orbit toggle. The world runs at 1×
  (`CityLayout.MAP_SCALE = 1.0`, main-island extent ≈576,000 px; the archipelago runs
  further southeast); `island_shape.gd`
  uses `MAP_SCALE = 8.0` on its SVG points. Prop instances and actors keep their
  authored size, matching the street scale.
- **The shoreline is an archipelago, not one polygon.** `island_shape.gd.polygons()`
  returns one closed ring per landmass (main island first, then the long southeast island
  and four islets) and `bake_island_shape.py` regenerates them from
  `assets/island_shape.svg`. `CityLayout.island_polygons()` / `beach_polygons()` are the
  plural accessors: `is_on_island` / `is_on_beach` / `closest_point_on_island` scan every
  ring, and `clamp_to_island()` projects to the waterline of the ring that contains the
  point (never a nearer island across a channel). `beach_polygons()` offsets each island
  outward and unions the results with `Geometry2D.merge_polygons`, so the close islets'
  sand rings merge instead of z-fighting as coplanar caps. `city_3d._build_ground()` lays
  every beach ring first and every grass cap second; the minimap, pause map and map editor
  loop the rings. `island_polygon()` / `beach_polygon()` still return just the main ring
  for one-outline callers (generators, probes): new coast/walkability code should use the
  plural accessors, never assume a single shoreline.
- **Island walkability uses `CityLayout.point_in_polygon`, not `Geometry2D`.** Godot's
  `Geometry2D.is_point_in_polygon()` runs a fixed bounding-box-corner test segment in
  float32; at this map's ~3e5 px extents that ray can graze a distant vertex and
  misclassify isolated island-interior points as outside. `clamp_to_island()` then
  projected the player to the nearest shoreline, which read as a random teleport to the
  edge of the map. `city.gd.is_on_island` / `is_on_beach` / `clamp_to_island` use the
  double-precision crossing test in `CityLayout.point_in_polygon()`; keep gameplay
  island/beach tests on it (small local polygons like roof AC footprints can stay on the
  engine helper). The clamp also refuses to project an island-interior point that is
  farther than the beach width from every beach edge.
- **SVG and prop pipeline.** Prop SVGs import at `svg/scale=4.0`; rendering code divides by
  `SVG_TEX_SCALE`. Props are slice stacks defined in **three** places that must agree:
  the SVGs in `assets/objects/`, `city.gd` (`PROP_TYPES`, `PROP_SLICE_KEYS`, slice arrays,
  radii), and `city_3d.gd` (`PALM_TEX` / `STOP_TEX` and scales). The `*.txt` slice exports
  mirror the Scratch originals.
- **Props and trunks are batched per (texture, shade, world cell).** `city_3d.gd`
  groups prop slices into one MultiMesh per texture+shade **per `PROP_CELL` (12k px)
  world cell**, and sets a tight `_prop_batch_aabb()` on each. The cell split is load-bearing:
  the old single island-wide MultiMesh had to claim a world-spanning `custom_aabb`, which
  meant every one of the ~5.1k props (and its shadow caster) was submitted on every frame no
  matter where the camera was. With per-cell bounds the engine frustum-culls both the colour
  and shadow passes (~3.25M -> ~2.75M submitted primitives on the shipped island at the
  gameplay zoom). Do not reintroduce a hand-set world-sized `custom_aabb`: a too-tight box
  pops a batch, so `PROP_AABB_MARGIN` (700 px) covers the widest slice quad, the sway yaw and
  the sign panels; trunk and streetlight/utility pole batches add half their height vertically.
  Materials and `QuadMesh`es stay shared per texture across cells (`_prop_mats`,
  `_prop_quads`). Every shadow-casting batch also carries a height-aware `extra_cull_margin`
  (tower height / prop top × `SHADOW_CULL_FACTOR` ~14.5 for the 4° dawn minimum, capped by
  `PROP_SHADOW_MARGIN`): without it a caster culled just off-screen takes its long low-sun
  shadow with it. Keep the margin when touching the flush paths; tight AABBs alone reintroduce
  the popping building shadows.
- **Palm trunks are low-poly cylinders.** `city_3d.gd` replaces every contiguous run
  of `pt-1` / `pt-1a` slices with one six-sided, flat-shaded cylinder (`_trunk_entry` →
  `_flush_prop_trunks`, one MultiMesh of the shared `_trunk_cylinder_mesh` per prop cell).
  The run top lands on the first crown slice (`pt-2`), the radius averages the two stamp
  widths (`TRUNK_BOTTOM_RADIUS` / `TRUNK_TOP_RADIUS`) and the cylinder reaches the grass
  (`TRUNK_BASE_Y`), not the legacy `PROP_BASE_Y` float. Bark colour is **sampled from the
  `pt-1a` slice itself**: `_wood_palette("pt-1a", TRUNK_COLOR)` builds a 16-bin luminance histogram of its
  opaque pixels and takes the 10th / 50th / 85th percentile tones (the art's #442d22,
  #693c27 and #684d43 fills); `palm_trunk.gdshader` scatters them with two octaves of
  world-space value noise. Keep the noise world-space (`TRUNK_NOISE_CELL` = cell size in
  world px): trunk instances stretch a unit mesh to a tall cylinder, so UV/object-space
  or triplanar patterns smear vertically. The palette values go to the shader as the
  art's sRGB components (the project's stylized material-colour convention); converting
  them to linear makes the dark bark collapse to near-black at noon. Store no visible
  trunk geometry in the slice loop: `PROP_TRUNK_SLICES` is the single switch. `pt-4` /
  `pt-5` fronds keep the CPU wind sway (`_animate_props`), but its cost is
  bounded on purpose: `_build_props` fills `_sway_grid` (`SWAY_BUCKET`) and each refresh only
  rewrites fronds inside the camera's visible radius at `SWAY_UPDATE_HZ` (12 Hz). Rewriting
  every frond in the island every frame was the single largest frame cost (~3.3 ms measured
  plus the Multimesh buffer re-upload it forces at draw time); keep the bucket/radius limits
  when touching the sway.
- **Ground foliage is decorative and derived.** `city_3d.gd._build_foliage()` runs at the
  end of `_build_props()` and scatters batched flat `foliage_fern.svg` / `foliage_shrub.svg` /
  `foliage_grass.svg` quads on grass around every palm, streetlight, avenue lamp and utility
  pole. It has **no map JSON entry and no 2D footprint** (no collision, no prop knock); it is
  a presentation-only understory. Positions are hashed from the anchor so a city always grows
  the same foliage, and candidates are rejected against the road+sidewalk corridor, the
  building polygons (via a coarse `FOLIAGE_BUILD_CELL` grid) and floor slabs. The floor test
  must stay exact (rounded rect / polygon), not AABB: a diagonal park path's bounding box
  covers most of the lawn around it and would sterilise the park. The art imports at
  `svg/scale=4.0` and goes through `_prop_mat()` / `_flush_prop_group()`, so it shares the
  prop lighting, rim, shadow and per-cell culling rules. Keep the pass inside the prop
  rebuild path so adding/removing a palm updates its understory; do not give it collision.
- **Streetlight shafts are low-poly poles on a rectangular plinth.** `city_3d.gd`
  collapses a contiguous run of `sl-1` slices into one six-sided, flat-shaded, slightly
  tapered pole standing on a box plinth (`_street_pole_entry` → `_flush_prop_street_poles`,
  one shared unit-height mesh Y-scaled per lamp and batched per prop cell). The plinth bottom
  is sunk to `STREET_BASE_BOTTOM` so it never floats over the raised sidewalk, and the shaft
  runs up through the topmost arm slice (`STREET_POLE_TOP_LAP`) so the head is attached. The
  cobra head art (`sl-3`, which already includes the arm; custom stacks may still layer `sl-2`
  arm stamps) deliberately stays as the original flat prop quad: that
  art is authored as a horizontal sprite and reads correctly from the top-down gameplay
  camera. The pole material is one shared dark-steel `StandardMaterial3D`
  (`STREET_STEEL`, cull disabled like the trunk); the batch adds half its pole height
  vertically to `_prop_batch_aabb()`. `_street_add_lamp()` still derives the real-light head
  position from the `sl-3` slice height, and `city.gd`'s `STREET_RADIUS` matches the 60 x 60
  plinth footprint. Keep the shaft run and plinth in this pass rather than re-adding `sl-1`
  quads to the static slice groups.

- **Utility poles are timber posts with real crossarms.** `city_3d.gd` collapses a
  contiguous run of `up-1` slices into one eight-facet tapered wooden post
  (`_utility_pole_entry` → `_flush_prop_utility_poles`) and turns each `up-2` slice into a
  **real low-poly crossarm assembly** (`_utility_crossarm_mesh`: box beam, four ceramic
  insulators, transformer can) batched through `_flush_prop_utility_arms`, not a flat sprite.
  The flat `up-2` art is a thin bar; alpha-scissoring it made the plank vanish at gameplay
  zoom while its shadow kept drawing, so the bar is vertex-coloured geometry sharing
  `_cmat(0.9)` and one MultiMesh per world cell. The post material is
  `palm_trunk.gdshader` with the palette sampled from the `up-1` stamp
  (`_wood_palette`, a widened `UTILITY_NOISE_CELL` so it reads as sawn timber). Generated
  placements put them on one side of a road, on the verge behind the sidewalk, yawed so the
  bar crosses the wire run; `city.gd`'s `UTILITY_RADIUS` (40) is the post footprint, not the
  overhead arm. The fallen pose (`_build_fallen_utility_pole`) topples the post and drops the
  same bar (transformer omitted) face-up at its tip.
  **Each standing pole strings three overhead wires to its two closest neighbouring poles.**
  `_build_utility_wires` pairs every recorded standing pole (`_wire_pole_record`) with its
  two nearest poles in 2D, dedupes each A↔B pair, and builds one mesh per span containing three
  shallow-catenary ribbons (`_wire_span_mesh`, `UTILITY_WIRE_*`): one per conductor on three
  of the crossarm's four insulators, sag = 3% of the span capped at 180 px, 5 px wide,
  unshaded double-sided. Each span is its own `MeshInstance3D` under `Props/Wires` so it
  frustum-culls and a knock can hide exactly the spans touching that pole
  (`_wires_by_prop`, cleared in `_clear_prop_state`). Wires are visual only (no collision).
  The near-plane rule matters: `City3D._follow_player` sets `camera.near` to half the hover
  distance, so on very short windows at the closest zoom the 871-high wires (and the 736-high
  streetlight heads) sit inside the near plane and disappear — normal gameplay zooms keep
  them visible.

- **Car paint layers.** `car.gd` stacks two quads: `Body` (`car_body.svg`, gets the
  traffic tint) and `Lights` (`car_lights.svg`, white albedo, drawn one `z_index` above).
  Tint only the body (see `_apply_tint`); tinting the whole car darkened the glass and
  lamps into the paint. `_install_paint` swaps the Body's generic actor material for
  `car_paint.gdshader`: same alpha scissor/shadows, but brighter tinted paint plus a faint
  procedural sky/cloud reflection (the sky that would be above the camera, like the water
  shader). It passes `PAINT_LIFT` (1.14) as the shader's `paint_lift`: the batched parked
  cars keep the shader's 1.05 default, and the moving fleet otherwise reads a shade darker
  against the road, so the lift makes a real car match a parked row's brightness (retune it
  with the parked batch). The cloud field is UV-anchored with a per-car seed and slow time
  drift, so it reads on the panel without strobing while the car drives. It moves the
  generic material's edge-light `next_pass` across; don't add a matching material for the
  `Lights` layer. Both SVGs share the same canvas and deform together
  (`ActorMirror3D.mirror_body_deformation`),
  so they must be regenerated as a pair with `split_car_layers.py`, not edited
  independently. The `Lights` material can be emissive (texture-driven, see
  `_brighten_lights`), but that is currently disabled via `LIGHTS_EMISSIVE` in `car.gd`.
  The `Lights` sprite also carries the `no_edge_light` metadata because its glass/lamp
  holes would trace a second busy outline; only the painted `Body` gets the edge light.
  `_match_parked_light_filter()` switches the car's `Lights` material to mipmapped sampling
  (`parked_car.gd` does the same for a knocked car), matching
  `City3D._parked_lights_mat` so the glass/lamp sheen does not alias darker on the moving
  fleet.
- **Actor edge light.** `actor_3d.gd` adds `sprite_edge_light.gdshader` as the material
  `next_pass` for every lit sprite quad (car.gd carries that next pass over when it swaps
  the Body quad to `car_paint.gdshader`). The shader builds the rim from the sprite's own
  alpha (two concentric alpha rings), so it follows flips, weapon swaps and the dented car
  mesh automatically. The rim is **directional**: `City3D._apply_lighting()` sets the shared
  static `ActorMirror3D.set_edge_light(color, strength, dir_towards_sun)` (throttled to
  `LIGHT_APPLY_STEP`, one in-game minute, because the 20-minute day cycle moves the sun
  ~0.17° per step and pushing the same uniforms every rendered frame was ~900
  RenderingServer writes; see the throttle rules below), and
  the shader projects that world direction into each quad's UV frame via `MODEL_MATRIX[0]`/
  `[1]` so rotated and flipped quads put the glow on the lit side. Do not draw a rim in the
  2D source: the 2D sprites are hidden and the 3D twin is the visible layer. Set
  `no_edge_light` metadata on a `Sprite2D` to opt that layer out.

  Two extra rules keep it honest. **Shadows:** `ActorMirror3D._probe_sun_shadow()` casts
  three throttled rays (0.1 s per actor) toward the key light against the layer-1 3D tower /
  sign-panel colliders that actually cast the visible shadows; the smoothed result scales
  the key lobe only, so a sprite standing in a building shadow shows no sun rim. **Local
  lights:** car headlight spots (`car.gd`) and the streetlight pool (`city_3d.gd`) join the
  `rim_lights` group with a `rim_ref_energy` meta; `City3D._refresh_rim_lights()` filters
  them to the ones currently emitting on the `RIM_LIGHT_REFRESH` (0.25 s) budget cadence and
  `ActorMirror3D._pick_rim_lights()` turns the two strongest into distance/cone-weighted
  coloured lobes, so headlights and lamps bend the rim warm at night even where the sun key
  is shadowed.
- **Per-frame uniform pushes are throttled and de-duplicated.** `city_3d.gd._apply_lighting()`
  early-outs unless the clock moved `LIGHT_APPLY_STEP`; `ActorMirror3D` re-solves its rim at
  `EDGE_LIGHT_UPDATE` (10 Hz, quantized visibility) and only writes when the pushed uniform
  set actually changed; `_fit_shadow_cascades()` only rewrites
  `directional_shadow_max_distance` when the hover distance moved; the streetlight pool stops
  re-notifying the renderer once a slot's level settles; car headlights sample the day factor
  at 4 Hz and skip `SpotLight3D` writes while the eased energy is unchanged. These are all
  "same pixels, fewer RenderingServer calls" changes — keep the de-dupe when editing them,
  because each twin owns a per-quad `ShaderMaterial`, so the old every-frame push was
  ~900 writes for values that change at ~1 Hz.
- **Stacked props share the actor rim.** `city_3d.gd._prop_mat()` gives every batched flat
  prop slice (palm frond, avenue lamp, streetlight) the same
  `sprite_edge_light.gdshader` as a `StandardMaterial3D.next_pass`, with the rim width
  derived from the 4x-imported texture so it keeps the actor sprites' world-space
  proportion. (Palm trunks, streetlight/utility posts and the utility crossarm are real
  geometry and get no sprite rim: their facets are lit by the regular sun/moon lights.) `City3D._apply_lighting()`
  pushes the key colour/strength/direction to the cached prop materials through
  `_update_prop_edge_light()`, scaling the strength by `PROP_EDGE_OPACITY` (0.5) so the
  stacked slices' rims read at half the actor rim's opacity. Props are one shared material
  per (texture, shade) across
  the whole island, so they take the **key rim only**: per-lamp local lobes would glow on
  every prop on the map, and the tower-shadow probe is per-actor (raycasting every one of
  ~9k palms is not affordable). Stop-sign panels stay rimless because they are upright and
  the projection assumes a ground-facing sprite.
- **Bullets and crash particles are a 2D layer in the 3D scene.** Their gameplay stays
  on `Area2D`/`Node2D` (`bullet.gd`, `crash_fx.gd`), but the visible tracer, smoke trail,
  impact and crash burst are flat textured quads / `CPUParticles3D`s parented to one
  world-space `Fx3D` root under `City3D` (`fx_3d.gd`). This is the same rule as actor
  twins and skid marks: a CanvasItem overlay is composited after the 3D pass, so it can
  never be occluded by towers and never takes real lighting. The FX sit at `FX_Y` (96),
  above the actor quads but far below the roofs; they use lit `StandardMaterial3D`s so the
  sun/moon, building shadows and streetlight/headlight pools shade the smoke. Keep the
  particle material's `vertex_color_use_as_albedo` on (the colour ramp rides in as vertex
  colour) and keep sparks unshaded/additive on purpose. Do not move this back to
  `CPUParticles2D`/`Sprite2D`, and do not reintroduce a separate hand-tuned FX light tint.
- **The driven engine uses recorded RPM layers.** `vehicle_audio.gd.engine_streams()` owns
  six duplicated, forward-looping CC0 WAV resources; `player.gd` keeps six non-positional
  players running at one shared, narrowly trimmed pitch and equal-power crossfades only the
  adjacent RPM pair. Road speed supplies base RPM and `car.gd.drive_throttle` (the actual
  clamped keyboard/touch pedal) adds load/revs; idle is audible only while seated and every
  layer fades out on exit. Do not restart loops at layer boundaries, use a linear two-sample
  gain sum, or restore the old 0.72–1.65 pitch sweep over one synthesized oscillator. The
  engine bus has its own gentle lowpass; whoosh/crash synthesis and their buses are separate.
- **Crash audio follows impact energy and material.** Every physics resolver must pass its
  actual collider through `_crash_fx(contact, speed, collider)`; `car.gd._impact_surface()`
  maps cars, buildings/prop walls, metal props and palms to separate banks. Closing speed
  is continuous: `_play_impact()` equal-power crossfades the two adjacent cached severity
  layers (six pooled voices = three uninterrupted blended hits), with contact region and
  existing damage as smaller modifiers. Material dB offsets compensate for peak-normalized
  samples having different perceived loudness: a pole/sign ring must stay well below a full
  car impact (currently −8 dB; masonry −3, wood −4.5), and its modes must not dominate the
  body/crunch. Keep the 4 surfaces × 4 layers × 3 variants
  prewarmed during the first car's `_ready`; do not synthesize on the collision frame or
  go back to one quantized light/medium/heavy sample. The event-based helpers in
  `vehicle_audio.gd` must keep independently seeded timing/resonance variation and click-free
  tails; there are deliberately no imported crash recordings to keep web/single-file export
  self-contained.
- **The wind bed is procedural, seamless and staged.** `wind_ambience.gd` (added by
  `main.gd` as the non-positional `WindAmbience` player) synthesizes one 16 s stereo loop
  from a shared two-pole low rumble plus independent per-channel mid/high noise bands,
  gusted by incommensurate LFOs. The buffer is generated `CROSSFADE_S` longer than the loop
  and that tail is equal-power blended into the head, so sample 0 continues the raw signal
  after the last frame; do not replace the seam handling with a plain fade-to-silence (that
  reintroduces a swell/dip every loop). Building it in one pass costs ~0.9 s on the reference
  machine, so the sampler/filter state is carried across `_process` chunks under
  `FRAME_BUDGET_US`; keep the build staged and keep the node a plain `AudioStreamPlayer`
  so `pause_menu.gd`'s stream park freezes it. No recording is imported, so the web export
  stays self-contained.
- **Developer inspect mode is read-only for actors.** `dev_mode on|off` in the runtime console enables
  `dev_inspect.gd` (a mouse-ignore `Control` under `HUD`, added by `main.gd` before the
  pause menu). It maps the cursor through `City3D.ground_point()` (the same
  `_ground_hit()` un-projection `screen_aim_vector()` uses) rather than the 2D canvas
  transform, hit-tests walkers by a radius around the body (they have no physics shape) and
  cars by their own `hitbox_half()` oriented box, then formats
  `pedestrian.gd.debug_info()` / `car.gd.debug_info()`. Keep those snapshots pure: the
  inspector must never write gameplay state, and `City3D.world_to_screen()` is the
  matching projection for its world marker. Ctrl+C copies the current readout with
  `DisplayServer.clipboard_set` unless a `LineEdit`/`TextEdit` owns focus (the console and
  editor keep their own copy shortcut). The selected body stays sticky until another is
  hovered or dev mode is turned off, so a walker can keep moving while its state is read.
  Walkers also draw their walking paths as outlines (`pedestrian.gd`
  `debug_path_window()` faintly for every walker, `debug_path_full()` +
  `debug_zebra_ticks()` + `debug_path_extra()` crossing/dodge legs and a heading
  tick for the hovered one), projected with `City3D.world_to_screen()`.
  The one deliberate mutation is the explicit building-texture action (below): a click on a
  building sets only its `texture` folder and rebuilds the tower node, never movement/AI.
- **Building textures export one deterministic UV sheet and re-skin one tower.** A building
  dict may carry an optional `texture` folder (`user://building_textures/b_<x>_<y>`,
  machine-local, written into `City.to_dict()`; `from_dict()` restores it, schema v8 and
  `DEFAULT_MAP_VERSION` are unchanged). `building_texture.gd.build_layout()` is the single
  source of the UVs: walls are normalized to one winding (the exterior is to the right of
  each a→b edge, so the sheet reads left→right as seen from outside), each wall is an
  upright rectangle (top = wall top, bottom = ground), the roof is one top-down bbox
  rectangle, and all faces are shelf-packed at one uniform area-based texel density into a
  ≤2048² atlas. `export()` writes a `base.svg` of plain color blocks (wall hue keyed
  to the outward compass side, neutral grey roof, no text or guides)
  plus `layout.json` — the renderer matches saved face UV rects by index so a painted image
  stays valid; `albedo.png/jpg/webp/svg` beats the generated `base.*` fallback. Do not
  resize the atlas canvas or move the face rectangles: the UVs are fixed. `city_3d.gd`
  builds a textured building as its own `StandardMaterial3D` mesh in the **`Towers`** node
  (walls via `_textured_wall`, roof top via `_textured_flat_poly`, concrete parapet sides +
  the normal AC unit), with a per-building concave collider; untextured towers keep the
  batched vertex-coloured boxes. Towers live in their own node/batch precisely so
  `refresh_towers()` can re-skin after an export/apply without re-running the road/floors
  passes — keep that split (and `_clear_geo()`'s `"Towers"` entry). A missing texture file
  falls back to the normal batched tower, so a map copied to another machine still loads.
- **GDScript style.** Tabs for indentation; typed variables and returns where practical;
  `snake_case` members; `##` doc comments and inline comments explaining *why* and citing
  the Scratch original. Match the surrounding style instead of reformatting.
- **Scenes and resources.** Keep `.uid` files. Avoid hand-editing `.godot/` or imported
  binary artifacts. New scripts should keep the extensive header comments that describe
  intent and invariants.
- **Input.** Desktop/gamepad bindings are read directly in scripts with `Input.…` calls.
  The controls table above is the player-facing reference; the on-screen HUD info text
  was removed. Update this document and the touch guidance in the same pass as any
  control change.
- **The weapon wheel owns the only `Engine.time_scale` change.** `weapon_hud.gd` sets
  `Engine.time_scale = 0.25` while the hold-Q wheel is open and restores 1.0 on release,
  cancel, pause/focus loss, death, editor/console takeover and `_exit_tree`, and enables
  a muffling Master-bus lowpass (`WHEEL_LOWPASS_HZ`, meta-tagged `wheel_slowmo`) only
  while slow motion lasts. Its own
  wheel/flash timers run on wall-clock milliseconds so slow motion does not stretch
  them. Q is ignored whenever the console, map editor, a focused text field, the title
  loading gate or a ridden car owns input. The wheel sits in the `HUD` CanvasLayer above
  the HP bar and below the console/dev/pause/death overlays; its blur is a child
  `ColorRect` using `pause_blur.gdshader`, and the wheel/flash drawing lives on a second
  child CanvasItem above it (a parent Control's own `_draw()` runs before its children).
  The switcher's side gradient is its own `FlashBand` `TextureRect` (a runtime
  `ImageTexture` with a baked black alpha falloff — opaque at the bar edge, fully transparent
  at the outer end) placed between the blur and the drawing canvas, so the black smear stays
  visible over bright grass/sidewalk as well as asphalt and sits flush with the bar top/bottom.
  Its center is transparent under the bar, so the bar and the side gradients fade out at the
  same rate. Weapon icons are the supplied white silhouettes in `assets/weapons/weapon_icons/`
  (`fists`, `starterpistol`, `ak`, `dynamite`), imported at `svg/scale=8.0` with mipmaps so
  they stay crisp at HUD size; the switcher and wheel aspect-fit them rather than stretching,
  and the switcher uses the Archivo variable face.
- **Physics/renderer.** Jolt Physics and GL Compatibility are intentional. Test rendering
  changes in the real game, not only headless (3D visuals need a GPU context).
- **Per-object light cap.** The Compatibility renderer shades at most
  `rendering/limits/opengl/max_lights_per_object` omnis and (separately)
  `…/max_renderable_lights` positional lights per frame (the engine defaults are 8
  and 32) and drops the rest, which makes light pools pop as the camera moves. The
  project sets them to 64 and 80 to cover the HIGH preset's 56 simultaneous
  streetlamps plus `traffic.gd`'s 8 lit cars (2 spots each) and the player car; raise
  the settings whenever either budget grows, or the pools will flicker.
- **Fast cars flatten streetlights, utility poles and signs.** A car contacting a
  `streetlight`, `utilitypole` or panel-sign prop at `car.gd PROP_KNOCK_SPEED` (1400 px/s)
  or faster calls
  `prop.gd.knock_over()` instead of bouncing: the prop retires its 2D footprint,
  `City.knock_prop_over()` records `fallen` + `fall_dir` on the prop dict (persisted by
  `to_dict()`), and emits `prop_knocked`. `city_3d.gd` listens, hides only that prop's
  batched instances through `_knock_prop_instances`, and adds a one-off `FallenStreetlight`
  (pole topples flat, cobra head drops at its tip with a dead non-emissive material),
  `FallenUtilityPole` (timber post topples, the crossarm bar drops face-up at its tip,
  transformer omitted) or
  `FallenSign` (face art laid flat at the base; the car direction picks front/back face and
  topple side, and `_panel_sign_rest_y()` resolves the sidewalk/grass surface under it so the
  panel lands on the slab instead of inside it). Signs also queue-free their tracked
  `_sign_bodies` layer-1 panel collider so a fallen panel no longer blocks aim/shadow rays.
  Lamp props are recorded in
  `_fallen_props` so `_refresh_street_selection()` stops seating their night pool. Do not
  rebuild all props for one hit, and do not leave the standing footprint active.
- **Streetlight glow.** `city_3d.gd` collects each `streetlight` prop's sl-3 lens centre
  while batching props (no per-lamp nodes), then seats a persistent real `OmniLight3D`
  pool on **every** head whose pool can reach the view. Selection starts from the live
  view centre (`player.render_distance_radius()`: half-diagonal of the visible world rect
  plus a margin, centred on the player + `Camera2D` look-ahead) and adds the lamp's own
  `STREET_LIGHT_RANGE` plus `STREET_LIGHT_SELECT_PAD` (one selection interval of view
  motion: drive speed or an aim-camera pan). A lamp covers 3120 px of road, so a head that
  is still off screen would otherwise fade its pool in **inside** the view; the pad
  guarantees a new lamp seats while it is still fully off screen, and
  `_update_street_lights()` seats it at the live night level instead of fading up from
  zero. There is no nearest-N hand-off for normal play. The quality preset's
  `street_lights` value is a ceiling for pathological zoom-out (the map editor can
  put hundreds of lamps in view) and for very large/ultrawide viewports; the pool grows
  when a runtime preset raises it. Slots fade out before taking a new lamp, and lamps
  follow the car-headlight dusk band (off by day). The sl-3 material gets a
  luminance-masked emission
  texture (only the warm bulb), and must use `EMISSION_OP_MULTIPLY`: the default ADD
  operator adds the white emission colour to every texel and washes the entire head white.
  The pool colour is a deep orange (`STREET_LIGHT_COLOR`), and the lens emission is
  multiplied by `STREET_LIGHT_LENS_TINT` so the visible bulb glows the same hue as the
  pavement pool rather than a pale cream head; retune both together when changing the lamp
  colour.
  `generate_realistic_city.py` places these fixtures along every sidewalked road at a
  2.4k pitch in downtown/midtown and 3.3k elsewhere, alternating sides, with the pole
  90 px inside the curb and the arm yawed over the asphalt; rural farm/nature lanes are
  left unsidewalked and unlit, and decorative park/plaza lamps are separate. Keep that
  offset/yaw in sync with `_street_add_lamp` if the sl-3 art or arm length changes.
- **Shadow range follows the camera height.** `city_3d.gd` runs the sun as a single
  orthographic cascade and retunes `directional_shadow_max_distance` (only when the hover
  distance actually moves, see the throttle rule) in
  `_fit_shadow_cascades()` to `hover distance + SHADOW_RANGE_PAD`, with fade start at
  1.0. `project.godot` sets the directional shadow atlas to 2048
  (`lights_and_shadows/directional_shadow/size`): the fitted range is ~5.3k world px at the
  gameplay zoom, so the 4096 default spent 4x the shadow fill/tap cost for a top-down view
  of box and palm-blob shadows. Godot derives shadow splits from
  `[camera.near, min(max distance, camera.far)]`,
  so restoring a fixed max distance would push the ground outside the shaded range at
  drive/map-editor zoom and make every building shadow vanish. On Extreme,
  `city_3d.gd` additionally softens the penumbra with key-light elevation
  (`_refresh_shadow_softness()`: `shadow_blur` 1.5 at high sun → 3.0 at low
  sun/moon, throttled with `_apply_lighting()`), because the Compatibility
  renderer has no per-texel contact-hardening mode — the single PCF radius is
  scaled so short noon shadows stay crisp while long dawn/dusk shadows bloom.
- **The camera near plane fits the tallest roof, not the hover distance.** Buildings are
  authored heights × `BUILDING_HEIGHT_SCALE` (up to ~2850 px), so at the standing / slow-car
  / running hover heights (~2.3k–4.2k) the camera can sit at or just above a tall roof. The
  old `_cam.near = dist * 0.5` cut through that roof and the upper wall: a painted wall then
  read as if it floated above a missing roof (and the wall's top/text vanished). The fit in
  `_follow_player` now uses `_max_roof_top`, recorded by `_build_towers` (tallest authored
  height × scale + lip/AC margin), and shrinks the near plane to 90% of `dist −
  _max_roof_top`, never below `MIN_CAM_NEAR` (100). When the camera is well above every roof
  it keeps the larger half-distance plane, which is the case the original tightened plane
  was added for (distant road sublevel depth precision at editor zoom-out). Keep the near
  plane below any roof the camera is above; do not tie it to `dist` alone.

- **Quality presets are the one performance switch, with per-knob overrides on top.**
  `quality.gd` (`class_name QualitySettings`, autoload `QualityBoot`) resolves the preset
  with this precedence: `--quality` (dev harness, never saved) → the player's saved choice
  from the title-screen **Settings** panel (`user://von_city_settings.cfg`,
  `[quality] profile=`), which can be `auto` → hardware auto-detection (Web export, weak GPU
  name, ≤2 cores, <5 GB RAM → LOW) → HIGH. **Warm grade is on every tier**
  (warm noon sun/fill/ambient, ACES tonemap + saturation in `_apply_lighting`,
  unconditional warm branches in the road/sidewalk/grass/crosswalk shaders).
  **Extreme adds the photographic lawn/rougher road and higher budgets** (never auto-picked):
  `shader_detail` 3 (the `grass.gdshader` layered-turf path, the `sidewalk.gdshader`
  cracked/worn pour and the `road_asphalt.gdshader` rougher pour), 4096 shadow atlas,
  64 streetlights, 32 cars / 36 peds, 30 Hz minimap, 15 Hz rim, 8192 prop cells,
  denser `_build_foliage` clumps, elevation-scaled shadow softening
  (`shadow_blur` 1.5→3.0 with key-light elevation). Night is lifted (moon
  ~0.38→0.22, fill 0.20, ambient 0.34, brighter sky) so it stays readable. The base value for every knob lives in `PRESET_VALUES`
  (one table per profile); the title-screen settings panel is generated from `KNOBS` and can
  edit any individual knob, storing the edit in `overrides` (`[overrides]` section of the
  same cfg). `apply(preset)` copies the preset table, layers the overrides, then stores the
  plain static knobs: `render_scale`, `shader_detail`, `sun_shadows`, `shadow_atlas`,
  `prop_shadows`, `actor_edge_light`, `prop_edge_light`, `prop_sway`, `street_lights`,
  `car_headlights`, `max_cars`, `max_peds`, `minimap_hz`, `water_subdiv`, `edge_light_hz`,
  `physics_hz`, `static_cell`, `prop_cell`. Picking a profile or pressing **Reset to
  profile** clears the overrides (a preset means its defaults); the amber rows in the panel
  mark edited values. Note that `street_lights` is a **ceiling** on simultaneously lit
  streetlamps (every lamp inside the render distance is lit under it), not a fixed pool;
  `car_headlights` is the number of AI cars allowed a light rig, and the traffic/pedestrian
  sliders stop at the authored caps because those modules only ever shrink their fleet.
  Modules read those statics **at build time** (traffic.gd / pedestrians.gd in `_ready`,
  city_3d.gd / actor_3d.gd when creating materials, meshes and actors) and the live-only ones
  (`render_scale`, shadow atlas, physics rate) are pushed by `apply()`. A runtime preset
  change therefore needs a city rebuild; the console `quality` command calls
  `QualitySettings.apply(idx, false)` (pure preset, ignores overrides, saves nothing) and
  then `City3D.rebuild()`, which re-pushes `detail_level` into cached materials and drops
  the prop material cache. The title screen calls `set_render_scale_suspended(true)` so the
  menu renders at native scale and clears it on Start, before the city builds. Keep new
  quality knobs as statics here, add them to both `KNOBS` and every `PRESET_VALUES` table,
  and document which side (build-time vs live) they are on.
- **The internal render scale is content-scale VIEWPORT, not `scaling_3d_scale`.**
  `Viewport.scaling_3d_scale` is not implemented by the Compatibility renderer (measured:
  identical frame times at 1.0 / 0.5 / 0.25), so `quality.gd._apply_render_scale()` switches
  the root window to `CONTENT_SCALE_MODE_VIEWPORT` with `content_scale_size = window *
  render_scale` and `CONTENT_SCALE_ASPECT_EXPAND`, and restores the project's
  `CANVAS_ITEMS` mode at scale 1.0. This renders HUD + 3D at the reduced size and upscales to
  the panel, which is the only resolution knob that works on desktop GL and WebGL2 alike.
  `City3D._follow_player` derives the camera distance from
  `get_viewport().get_visible_rect()`, so it always matches the 2D view. `Camera2D.zoom` is a
  pixel ratio, so the authored zooms in `player.gd` are multiplied by
  `visible_rect.size.y / CAMERA_REFERENCE_VIEW_H` (648, the default window height) every
  update: a bigger window or the reduced render scale then frames the same world slice
  instead of reading as "zoomed out" at higher resolutions. Keep new speed/AI/light ranges
  in world units; only the camera zoom needs the resolution compensation.
- **Every heavy ground/road shader carries a `detail_level` cheap path.** `road_asphalt`,
  `sidewalk`, `crosswalk`, `grass`, `sand` and `water` declare
  `uniform int detail_level = 2` and branch on it (0 = LOW, 2 = full). The asphalt shader is
  the single largest fragment cost in the game (it covers most of a top-down frame), so its
  LOW path drops the tar crack network, the 4-octave FBM and the 3px/6px grain octaves
  (~190 hash samples/px → ~30) while keeping tone, markings and tire wear. `City3D` pushes
  the value through `QualitySettings.shade(mat)` at every material creation site; if you add
  another procedural ground shader, give it the same uniform and call `shade()`.
- **Solid tints travel as vertex colours, not per-colour materials.** The static batch pass
  creates one `ArrayMesh` per material instance, so a distinct albedo per tower/roof/floor
  used to mean a distinct draw call (and a second one in the shadow pass) for every tint on
  the island — ~180 street meshes. `_cmat(rough)` returns a shared
  `StandardMaterial3D` with `vertex_color_use_as_albedo = true` and a white albedo;
  `_box`, `_boxm`, `_flat_poly` and `_wall_poly` take the tint and only emit an
  `ARRAY_COLOR` when `_wants_vertex_color(mat)` is true (shader materials get no colour
  array). Result: every tower wall, roof slab, AC box and tinted floor slab merges into a
  handful of meshes with byte-identical pixels. If you pass a `_cmat` material you MUST pass
  the colour too, or the geometry renders white; `_mat`/`_flat_mat` still exist
  for single-instance meshes and anything that has no colour to hand.
- **Static batches merge by material, and cell splitting is opt-in.**
  `_batch_accum` keys buckets by `(material, cast flag, world cell)` with the cell edge from
  `QualitySettings.static_cell`. The default is effectively "one cell" (one mesh per
  material) because splitting the streets into 24k-px cells cut submitted primitives from
  ~2.0M to ~1.0M but cost ~40% frame rate on the test machine (767 small meshes vs 89 merged
  ones): per-mesh submission overhead beat the culling win. Keep the default merged, and
  treat `--static-cell 24000` as the experiment to try on a vertex-bound device. Never
  remove the cell key entirely — it is the only lever that shrinks the island-wide AABBs
  that stop the batched streets from being frustum-culled at all. Shadow-casting buckets
  carry `extra_cull_margin` (`Towers` use the live `_max_roof_top` × `SHADOW_CULL_FACTOR`,
  street curbs use `STREET_SHADOW_MARGIN`) so an off-screen caster's long low-sun shadow
  survives culling.
- **Draw calls and the shadow pass, not shader fill, are the low-end wall.** The
  `lowend_bench.tscn` cost split on the reference tree measured ~7.9 ms
  resolution-independent vs ~3.2 ms/Mpx of fill: at LOW's 0.27-0.38 Mpx that is ~1 ms of
  fill against ~8 ms of submission/script/vertex cost. Consequences: the LOW preset drops
  the sun shadow pass entirely (it re-submits every caster to a depth map *and* costs PCF
  taps per fragment — worth ~4x frame rate on the reference tree), and material merging
  (vertex colours, shared shader materials) is worth more than culling. Before adding
  geometry, check the bench's `draw` column and the `streets_nodes` / `tower_nodes` /
  `prop_nodes` counts it prints.

## Common change recipes

- **Add a prop type:** add SVG slices + imports → extend `city_3d.gd` texture maps and
  scale constants → add slices/radius/foot to `city.gd` (`PROP_TYPES`, `PROP_SLICE_KEYS`)
  → optionally add a palette entry in `map_editor.gd`.
- **Add a weapon:** draw its `arms-*.svg` held pose plus a white silhouette icon in
  `assets/weapons/weapon_icons/` → add the name to `player.gd` `WEAPONS` and the
  `_update_weapon_visuals` / fire branches → add it to `weapon_hud.gd` `ICONS`, `LABELS`,
  `AMMO_LINES` and `SLOT_ORDER` (keeping four slots at 90° works; more slots needs the
  sector angle/font sizing in `_draw_wheel` revisited).
- **Change the default island:** edit `generate_realistic_city.py`, then regenerate directly
  with `python generate_realistic_city.py --out large_city.json --road-signs` (the
  `--scale 1.0` default keeps the world scale; `--road-signs` runs the MUTCD completion pass
  while preserving intentionally rural, unsidewalked lanes; `PARKING_SHARE` controls how many
  roads in each urban role get curb bays). To change the coastline itself, edit
  `assets/island_shape.svg` and run `python bake_island_shape.py` — it bakes every closed
  subpath as one landmass ring and normalizes the main island to the 72,000-base-px frame
  the map data uses (all gameplay/visual coast code reads `CityLayout.island_polygons()` /
  `beach_polygons()`). Bump `DEFAULT_MAP_VERSION` in
  `city.gd` so existing saves are backed up, regenerate `large_city_preview.png`, and refresh
  `tour.gd` / `road_tour.gd` / `fps_bench.gd` / `lowend_bench.gd` / `_perf_probe.gd` spots if
  landmarks move. Before shipping run `eyesore_audit/audit_island.py`,
  `eyesore_audit/audit_overlaps.py`, the prop audits, `mutcd_audit_fix.py --check-only`,
  `profile_load.gd -- res://large_city.json` and `road_path_probe.gd -- res://large_city.json`.
  For an existing map, run `python scale_map.py --factor <target/current> --map-version <new>`
  in place. The legacy `generate_large_city.py` remains only for helper import/reference.
- **Change the map schema:** update both `to_dict()` and `from_dict()`, keep the schema
  `version` and `_meta.map_version` semantics consistent, update the Python generators
  (`generate_realistic_city.py`, the legacy `generate_large_city.py`, `osm_import.py`) and this
  document.
- **Add/adjust a road or junction feature:** update `city.gd` geometry/junction math and
  the matching `city_3d.gd` builder (and shader masks if paint is involved); if median
  gapping changes, keep `CityLayout.get_median_runs()` as the single source for the mesh;
  verify with `road_tour` or `quick_shot` screenshots.
- **Change exports:** update `export_presets.cfg`, and `build-von-city-html.bat` /
  `godot_inline_html.py` if the web single-file path changes. Keep `large_city.json` in
  each preset's `include_filter`. The Web preset's `exclude_filter` drops `*.png` (all
  screenshots; runtime art is SVG), the dev map JSON (`detroit_downtown*.json`, tiles,
  `maps/`, `eyesore_audit/*`) and unreferenced authoring assets (the Highway Gothic fonts,
  `PricedownBL.otf`, `prop_billboard.gdshader`, and the probe/tour/bench scenes) — without
  it, `export_filter="all_resources"` packs every imported screenshot and asset variant
  into the PCK. New artifact folders should get a `.gdignore` too, and the gzip-inlined
  single-file build is expected to stay in the ~20–25 MB range. The `exclude_filter`
  globs are case-insensitive (`String.matchn`), so exclude the unused Highway Gothic fonts
  by name (`HWYGCOND.TTF`, …) rather than `*.TTF` — a bare `*.TTF` also drops the Rubik UI
  face and the game fails to compile its HUD scripts.

## Verification notes

There is no automated test suite. Reasonable checks:

1. Open the project with Godot 4.7.2 and run it from the title screen. Before pressing
   **Start**, press **Settings**: the panel must list Auto / Low / Medium / High with the
   saved choice highlighted, show the detected GPU, core count, RAM and what Auto resolves
   to, and explain the highlighted profile. Below the presets, the custom settings list must
   expose every profile knob with its current value; moving one must turn that row amber and
   update the value label, **Reset to profile** must return it to the preset default, and
   picking a profile must clear all overrides. The profile and edits must be remembered after
   a restart (`user://von_city_settings.cfg`), and the title text must stay crisp even on Low
   (the render scale is suspended until Start). Start the game after e.g. disabling sun
   shadows or lowering traffic density and confirm the city/traffic obeys the override, not
   just the preset. Press **Start**:
   the title logo must stay up with the gold progress bar advancing through
   Ground/Roads/Junctions/Sidewalks/Medians/Crosswalks/Ramps/Buildings/Props and then
   "Traffic... 99%"; the game scene is only revealed at 100% (no empty-sky flash,
   no half-built streets). The window should stay responsive during the build because
   `city_3d.gd` stages it across frames. Building `main.tscn` directly still works
   (fps_bench/tour tools do that); they simply skip the title hand-over.
2. Exercise movement, aiming/firing, car entry/driving, traffic, pedestrians and the map
   editor (`E`, place a road/building, `F5`, reload). The camera must stay straight down
   and north-up on foot, in a car and in the map editor (no tilt or yaw on entry, while
   turning/reversing, or on exit), and the crosshair must hide while driving. Weapon
   switching: tap Q (and the gamepad Y / touch WPN button) to cycle, and press 1–4 — every
   real change must flash the bottom-centre black icon+name card and clear itself after
   about a second. Hold Q: the live frame must blur and the game slow to a crawl, the
   four-slot wheel (fists / pistol / AK-47 / dynamite) must open, moving the pointer (or
   WASD while the mouse is still) must highlight a sector with its name + ammo line in the
   centre, and releasing Q must equip it and restore normal speed. Esc, alt-tab/pause,
   death, opening the map editor/console or boarding a car while the wheel is up must
   cancel it without switching and restore `Engine.time_scale` to 1.0. Q typed into the
   console or a map-editor text field must not open the wheel. Crashing a driven car into a
   wall or another car must now also remove player HP (more for a faster impact, at most once
   per `car_crash_hurt_cooldown`), and a fatal crash must exit the car and show the death
   overlay; a hostile round that crosses the cabin must hurt the driver too. The recorded engine must idle softly
   on entry, move smoothly through the RPM layers with speed/throttle (no loop restarts or
   gain bump), fade fully silent after exit, and freeze with the pause menu. The wind bed
   must be audible under gameplay, loop without a click or a level dip at the seam (listen
   through at least one full 16 s loop), and also freeze with the pause menu. Peds should
   stay on the sidewalk
   centers on both strips, walk on the right (one direction per strip), cross only at
   zebras (turning back across the road there) and turn back at junction gaps. Car dodge:
   drive a car straight at a walker from its front/side — it must dash sideways off the
   predicted path (never stand in it) and then step back onto the nearest sidewalk, while a
   car approaching from directly behind (outside its FOV) or passing on a farther lane must
   not trigger it; a second threat immediately after the dodge is suppressed by the cooldown.
   Head look:
   walkers should visibly turn their heads toward passing cars and nearby buildings while
   walking (narrower range), and standing/waiting walkers should also swivel the torso
   toward a wreck or an off-road car; a shot driver or a car shoved onto the sidewalk is
   the strongest gaze magnet apart from the player. Walk past a walker: it should glance at
   you; hold a pistol/AK (1–3) and it should lock a stare on you, even turning toward a gun
   behind it, and keep staring until you switch back to unarmed. Bravery: fire a pistol near a
   group — every LOW and MED walker must bolt along the sidewalk away from the shot (a shot
   whose tracer passes close always makes them run), while a HIGH walker (about one in five)
   must instead stop, raise the `arms-pistol.svg` pose and shoot back with muzzle flash and a
   pistol report; its rounds must subtract player HP and shake the camera, walls/cars must
   block them, and no more than `GUN_RETALIATE_MAX` should fire at once. Its aim trails you by
   ~0.2 s, so a steady strafe should make the rounds land behind you rather than on you. A HIGH shooter must
   not drop the gun and flee when hit; it fights until it dies or you leave `shoot_range`.
   Fist combat: switch to weapon `1` and punch a walker — LOW flees, MED and HIGH turn and
   brawl, throwing visible jabs that subtract player HP. Punch a MED brawler down past 30 %
   health: it must lose its nerve and run. Punch a HIGH brawler down: it must keep fighting
   (never loses bravery), and killing it must pop out/remove the body and spawn a
   replacement elsewhere. Hold AK fire on a fleeing runner until it reaches a junction: it
   must run across the side street's zebra on the corner and keep fleeing along the same road
   (rather than stopping at the curb), and cars on that side street must brake for the crossing.
   A corner with no side-street zebra (or a road end) still holds, still panicked, rather than
   stuttering back and forth at the crosswalk, then recovers once the burst ends. Watch a few
   seconds of a
   stopped/waiting ped: the head must
   not pin itself at max yaw forever — the hold should expire and look somewhere else.
   Crosswalk yield: watch a car approach a zebra while a walker waits there — the car must
   brake to the painted stop bar before the walker steps off and hold until the walker is
   on the far sidewalk, then accelerate; a car turning through that crossing must pause
   too. A car on the cross street going straight through the junction must *not* stop for
   the other road's zebra.
   Streetlight/utility-pole/sign knockout: drive the player car into a kerbside lamp,
   utility pole or panel sign at
   speed — the lamp must topple flat (pole on the ground, head at the tip), the utility post
   must lie flat with its crossarm face-up at the tip, and the sign must
   lie face-up on its sidewalk/grass surface at its base, the old 2D footprint must stop blocking traffic, a knocked sign
   must stop blocking aim/shadow rays (its 3D panel collider is removed), the lamp's night
   pool must go out on the next selection pass, and the fallen state must survive an `F5`
   save / restart. A slow nudge below 1400 px/s must still behave like an ordinary solid prop.
   Parking: on a road with the editor's **Curb parking** switch on, confirm the asphalt is
   visibly wider than the painted lanes on both curbs, the white edge line and tire-wear
   bands stop at the parking bay, and tinted parked cars stack nose-to-tail in that bay,
   facing with their curb's travel direction, with occasional 1-3-car empty stretches. A
   road with the switch off must stay at its travel width and have no parked cars. None may
   straddle a lane line, junction box, zebra or tactile corner. Walk/drive into one: the
   player and traffic cars must be blocked by the 2D footprint (bullets too), while AI
   traffic keeps flowing in its lanes; toggling the switch (hover the road, click it) must
   add/remove the bays and respawn/clear the cars; a map edit that moves/erases the road must
   move the cars with it (no orphan blockers). Ram a parked car at speed: its batched copy
   must vanish, the static blocker must retire, and a matching tinted rigid-body car must
   slide/spin off the impact, collide with traffic/walls and settle under friction; hitting
   it again should shove it, and a building-only map rebuild must not resurrect the static
   copy underneath it. Hijack: press `F` hugging a parked car and the lockpick bar must open
   (the player stands still, the crosshair hides, `Q`/pause/`Esc`-pause/dev clicks stay out);
   three green hits must steal it into a drivable claimed car and board it, three misses must
   lock it for a few seconds, and a map edit / death must abort the attempt.
3. For map-load cost, run `profile_load.gd` headless (append `-- res://large_city.json` to
   profile the shipped island; the default is Detroit). It loads exactly one map (it turns
   off `City.autoload_default`) and prints per-phase timings (`get_road_frame` phases,
   ribbon/sidewalk/median/crosswalk passes) plus the city build total. On the 2026-12-03
   ship working tree the measured headless `TOTAL` for the 1× `large_city.json` is ~17 s
   (218 roads / 1,061 buildings / 578 floors / 3,823 props, 340 junctions / 672 zebras,
   2,348 parked-car slots) and
   `road_path_probe.gd` reports a single connected graph (873 nodes / 1167 edges) with 24/24 routes. For traffic
   invariants, run
   `traffic_probe.gd`. A quick pedestrian check:
   after the build, confirm the `Pedestrians` node reports routes/spots and that walker
   positions stay within ~3 px of their route's sidewalk offset (pedestrians logged no
   `POS OFF` during validation). For the evasive swerve, shoot a driver dead on a multi-lane
   avenue and watch a faster car close on it: the follower should visibly yaw into an escape
   line (which need not be a lane centre), hold it past the wreck and re-rail on its own line —
   its physical `_lane_offset` must stay inside `traffic.swerve_bounds()`.
4. For visual/road changes, use `tour.tscn` / `road_tour.tscn` / `quick_shot.tscn` and
   compare screenshots. For the night streetlights, scrub `time_of_day` to ~0 with a
   zoomed-out/driving camera (the 736-high heads sit inside the close-up near plane) and
   confirm the bulbs glow warm and **every** lamp whose prop is on screen casts a pool:
   walk the camera to a screen edge and no lamp should switch on/off inside the view, and
   zooming out should raise the lit count (up to the preset's `street_lights` ceiling)
   without a visible snap. For the actor edge light, scrub ~9h and ~15h: the player's rim
   must move to the sun-facing side of the *world* (west/left, then south/down) whatever
   the sprite rotation; stand in a tower shadow and it must disappear; at night park a car
   facing the player and the rim must turn warm on the edge facing the headlights. For the
   stacked-prop rim, look at a streetlight at noon and after dark: every flat slice
   (pole, cobra head) should show the same sun/moon-facing rim, upright stop-sign panels
   should stay unchanged, and palm fronds should still rim while their low-poly trunks
   read as plain lit cylinders (no sprite rim). For sidewalk corners, `quick_shot` a
   downtown 4-way (e.g. `-4000 -5000` on `large_city.json` at zoom ~0.32) and check:
   the concrete corner follows the rounded asphalt curb return (no square concrete
   bridge over it), each zebra landing carries a **brick-red dome band** that follows the
   rounded curb return (the old code left a square pad straddling the corner), the domes
   stay round across the curve, no grass hairline runs along the fillet/strip seams, and
   the band stops cleanly at the tangent points instead of painting across the zebra.
   Also check the inset curb line at that same 4-way: a thin dark seam runs parallel to
   every road-facing slab edge, stops at the junction mouths (never a band across the
   intersection asphalt), follows the rounded corner returns, and is covered by the
   dome band where the two overlap. For skewed crossings, `quick_shot` the rotated
   downtown/west-midtown seam around `-48000 0` (zoom ~0.12): no raised sidewalk strip or
   block floor slab may appear over the asphalt, the block corners must be rounded, and the
   lane dashes must read as long MUTCD strokes (not a dotted texture). At any **T-junction**,
   check both sides of the through road: the stub-facing sidewalk is gapped across the stub
   mouth (with rounded corner bulbs), while the **opposite** sidewalk must run continuously
   across the stub's butt end. A stub that overshoots the centerline by ~300 px made that far
   sidewalk show a grass notch (the capsule end cap); sample a residential grid T-junction
   from `large_city.json` (the estate connector around `100000 -65000` is one quick view).
   For the ground foliage, `quick_shot` a park palm (e.g. `-45888 -50083` at zoom ~0.3) and a
   sidewalk verge: fern/shrub/grass clumps must sit on grass only — never on asphalt, a raised
   sidewalk, a park path/pond slab or a building footprint — and removing a palm in the editor
   must remove its clump ring on the next prop-only rebuild (the foliage has no collision).
5. Re-run `build-von-city-html.bat` after export-related changes and open the resulting
   `von-city.html` from a local HTTP server (browsers often block WASM from `file://`).
   The file should be ~20–25 MB (not ~65 MB): the builder prints the final size and the
   uncompressed payload size. If it balloons, check that the WASM/PCK were actually
   gzip-inlined (`--no-compress` disables that on purpose) and that the Web preset's
   `exclude_filter` still drops the dev screenshots/maps. In the browser console the only
   expected error on a `file://` load is the harmless "ServiceWorkerRegistration … about:blank"
   warning; the title screen must appear with the loading bar advancing to the city.
6. For frame rate, run `res://fps_bench.tscn` windowed (never headless): it disables
   vsync/FPS cap, walks ten island spots (civic square, downtown, park, stadium, airport,
   road circuit and both coasts) and prints avg / 1% low / worst FPS per spot
   with draw-call and car/ped context. Compare a change against a noon baseline and a
   `-- --night` baseline on the same machine; the window must stay focused. Traffic and
   pedestrians are randomized per run, so treat a few-percent delta as noise until it
   repeats.
   For the **Chromebook-class target**, run `res://lowend_bench.tscn` instead: it uses
   the 1366x768 panel size and the preset the device would select, splits each frame into
   resolution-independent and per-pixel cost (two render scales), scales them by the
   documented Celeron N2840 / Bay Trail ratios, and prints a PASS/WARN/FAIL prediction
   against 30 fps plus a memory gate. Treat a WARN as "unproven": confirm on the device
   with `chrome://gpu` and a 60 s warm-up. `-- --simulate` replays the worst spot at the
   predicted frame time so the pacing and input latency can be felt. Watch the `draw`
   column and the `streets_nodes` / `tower_nodes` / `prop_nodes` counts when adding geometry:
   the split shows submission cost, not shader fill, is usually the wall.
   For the editor overlay, open the editor with the Road tool and a large pending
   curve: frame rate should stay interactive on the shipped island (the pre-fix tree
   measured ~7.5 fps / ~14.6k overlay draw calls; the fixed tree measures ~50-70 fps /
   ~750, with or without an island-spanning ghost), and panning the view should not
   change the draw-call count much.
7. Pause menu: press `Esc` (and alt-tab / click another window) — the game must freeze, the
   live frame must fade from clear to a blurred/dimmed backdrop, and the header must show the
   horizontal VON CITY logo on the left with `PAUSE` on the right (Rubik, not Pricedown), the
   map centred on the player. Drag / WASD scroll, wheel or `−`/`+` zoom, and click to drop
   a waypoint: the pin appears immediately, the gold A* route follows streets and ends at the
   nearest reachable street access (the footer reports `ROUTE · …` and the nearest-street
   distance), and the same yellow line appears on the HUD minimap after resuming, plus a gold
   guide arrow in the world just ahead of the player/car aiming along the route (it swings into
   corners early, grows while driving, and disappears within ~420 px of the waypoint; with the
   game paused it stays hidden behind the blur). Right-click
   / `CLEAR` removes it; `RESUME`, `Esc` or closing the menu restores the game and any parked
   audio. On the LOW preset (0.6 internal render scale) the header, map and footer must all fit
   the shorter logical viewport. `Esc` must do nothing while the title-screen loading bar is
   up. After touching the road graph, run `road_path_probe.gd`: 24/24 random routes plus the
   block/coast/water waypoints must resolve, and route points must stay on the sampled
   centerlines.
8. Building textures (dev mode): run `/` → `dev_mode on` and hover a building — the top-right
   panel must switch to `BUILDING #…` (footprint, visual height, `N walls + roof`, texture
   state) and a cyan footprint outline with one a→b tick per wall must mark it. Left-click:
   `user://building_textures/b_<x>_<y>/` must now hold `base.svg`, `layout.json` and
   `README.txt`, the panel must report `base.svg`, and only that tower must change (flat
   color-coded walls, roof rectangle; the rest of the city stays batched). Open `base.svg`
   in an SVG editor: each wall is an upright, compass-hue elevation, the roof is one grey
   rectangle, and there is no text or guide overlay. Paint a
   copy, save it as `albedo.png` at exactly the canvas size in that folder, and click the
   building again: the painted image must appear with only the short Towers pass (~0.2 s),
   not a full city rebuild. Verify orientation with a test sheet: a top→bottom green→red
   gradient must read green at the wall top and red at its base, and the u=0 (blue) edge must
   be on the left of the face as seen from outside. At the standing, running and slow-car
   camera heights, the roof and the upper wall (including the painted text near the top) must
   stay visible together — no clipped roofline that makes the wall texture look like it
   floats above the roof. `X` must restore the normal batched
   tower (export files kept), `Ctrl+click` must rewrite `base.svg`/`layout.json` without
   touching `albedo.*` (and leave the previous sheet as `base.svg.bak`), and `F5` + restart
   must keep the applied texture (the building's `texture` key). The panel must name the
   active file and its pixel size; a deliberately square/trimmed `albedo.png` must raise
   `WARNING texture aspect != atlas`. The click must not fire the weapon or punch, and
   clicks are ignored while the map editor is editing or the console is open. A building
   whose `texture` folder is missing must fall back to its normal batched tower.

## Gotchas

- **Godot version:** the project targets **4.7.2**. Older/newer engines may fail to open
  scenes or change rendering behavior.
- **Bundled binaries are not in git.** A fresh clone has no Godot executable, no exported
  `.exe`/`.pck`, and no `von-city.html`. Do not assume they exist.
- **The current tree has untracked source/data.** At the time of writing, files such as
  `mobile_controls.gd`, `vehicle_audio.gd` and several dev tools are
  present but untracked. (`large_city.json` / `large_city_preview.png` ship tracked since
  the v4 map commit.) If the remaining files are not committed, a fresh clone will lack
  those systems; check `git status` before assuming a clone is complete.
- **Map scale vs actor/prop scale.** The shipped map and island run at 1×, and prop
  instances (palms/lamps/signs) and actors/vehicles keep their authored size, so
  everything matches: a 2-lane street's painted carriageway is ~960 px (1680 px of asphalt
  including both 360 px parking bays) while a traffic car is ~594×200 px.
  Do not shrink the world again without also scaling the actors (and retuning
  speeds/camera/light ranges) — a miniature map with full-size characters gridlocks
  traffic and dwarfs the streets.
- **`user://` save overrides the shipped map.** If a code change to `large_city.json`
  seems to have no effect, check/remove the user save (or bump `DEFAULT_MAP_VERSION`).
  The editor saves only on **F5** (there is no autosave); boot then prefers that file.
  A save from another world scale is retired to
  `von_city_map.json.pre_v<version>.bak` and ignored: a pre-revert 0.15x save has
  `_meta.map_version` 4 (< 5) and the shipped 1x map boots instead; a pre-parking save is
  version 11 (< 13), and the first parking pass's v12 save is also retired. To keep its edits,
  back it up and run `scale_map.py --factor <target/current> --map-version 13`
  against a copy (`--in/--out`), then put the result back as the live save.
- **The saved performance profile and custom knobs also override auto-detection.** The
  title-screen Settings panel writes `user://von_city_settings.cfg` (`[quality] profile=`
  plus `[overrides]`). If you change the GPU detection heuristics, or a machine suddenly
  boots in LOW/MEDIUM and you expect HIGH, check that file (or pick **Auto** in the menu).
  A custom knob left over from an earlier session can also make one profile look wrong —
  the amber rows in the panel show which ones are edited, and **Reset to profile** (or
  choosing a profile) clears them. `--quality` still wins for a single run (ignoring
  overrides), and the in-game console `quality` command is session-only and pure. Deleting
  the cfg re-detects with no overrides.
- **Web export needs `large_city.json`.** It is added via `include_filter`; if the map is
  missing, `city.gd` falls back to a legacy save or a blank/default city.
- **Building texture folders are machine-local and not exported.** The dev export writes
  under `user://building_textures/` and the map only stores that `user://` path. Moving a
  saved map to another machine (or into the web build) leaves the path in the building dict
  but the files are absent, so `City3D` silently falls back to the batched tower — re-export
  or copy the folder there to restore it. `base.svg` is the editable sheet, but the atlas
  canvas size and face-rect positions are the UV contract (`layout.json`): do not resize or
  crop them. Ctrl+click rewrites `base.svg`, so paint `albedo.png` (or another `albedo.*`)
  rather than editing `base.svg` in place; a force re-export now leaves the previous
  `base.svg`/`layout.json` as `*.bak`.
- **A "warped/projected wrong" building texture is almost always the wrong import file or
  canvas.** The mesh UVs are per face and verified; the dev panel's `texture` line names the
  file actually used. If it says `base.svg`, no `albedo.*` was found (wrong folder, wrong
  name, or a double extension such as `albedo.png.png`) and the flat generated sheet is what
  you are looking at. If each wall shows a crop of one picture, the image is a single
  texture, not the atlas — paint inside the face rectangles (never replace `base.svg` with a
  facade/photo). If the panel prints `WARNING texture aspect != atlas`, the export was
  trimmed ("drawing"/"selection" bounds) or resized to a different aspect; export the whole
  page at the atlas size, or an exact multiple of both dimensions. The roof is a top-down
  bbox projection (a non-rectangular outline stretches at its edges by design); walls are
  vertical per-edge quads.
- **SVG importer drops `<text>`.** Keep sign lettering as paths. (The building base sheet is
  not imported by Godot: it is generated as text and rasterized at runtime with
  `Image.load_svg_from_string`. It intentionally contains only color-block `<rect>`s, so the
  sheet and its flat fallback preview are identical clean color blocks.)
- **`@tool` city_3d preview** can build in the editor; be careful not to assume the editor
  viewport matches runtime lighting/camera exactly.
- **Large assets:** the city JSON, screenshots and export binaries are big; prefer
  targeted reads (`rg`, offsets) over dumping whole files.
- **Windows-specific build script:** `build-von-city-html.bat` is batch/`cmd`; on other
  platforms call `godot_inline_html.py` directly.

## Maintenance: keep this file current

**This file must be updated in the same change whenever it could become outdated.**
Treat `AGENTS.md` as part of the code, not optional documentation.

Update it when you change any of the following:

- entry scenes, main scene, node wiring, or the startup/title flow;
- file/folder layout, new major scripts, removed systems, or renamed tools;
- controls, HUD text, or touch behavior;
- how to run, profile, test, build or export (including export presets);
- map schema, save location/versioning, default map, generators or import workflow;
- coordinate conventions, asset/prop pipeline rules, or architecture invariants;
- known limitations and gotchas.

When updating:

1. Verify statements against the code rather than trusting older prose.
2. Prefer editing the relevant table row or bullet over rewriting the file; keep it concise.
3. Update the **Last verified** line (date plus commit/working-tree state) when you have
   reviewed the file.
4. If a change makes a section obsolete, delete or rewrite that section — leaving stale
   instructions is worse than omitting them.

If you are unsure whether something is still accurate, inspect the source before relying
on it. When in doubt, keep the file short and point to the authoritative file/header
comment instead of duplicating details that drift.
