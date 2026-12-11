# Build history

Changelog and the long "last verified" narrative were moved out of `AGENTS.md`
so the index stays small. Newest state first. When you re-verify the tree, update
the short line in `AGENTS.md` and append here.

## 2026-12-11 — GitHub sync cleanup

Removed vestigial build/analysis scratch that did not belong in the repository: the
`swarm/` build-process notes and logs, the `eyesore_audit/agent_*` one-off agent folders,
the duplicate `maps/detroit_downtown.json` (byte-identical to the root import), throwaway
probes (`_aim_probe`, `_shadow_probe`, the hard-coded `probe_*.py` scripts,
`check_player.txt`, `palm_tree_render.png`), unused art (`avenumediansign.svg`,
`assets/vehicles/download.png`, the raster logo), root slice-list duplicates
(`palmtree.txt`, `avenuelamp.txt`, `streetlight.txt`) and an unrelated 255 MB installer
exe. `.gitignore` now covers `/build/`, `*.idsig`, `/swarm/`, `/maps/` and the removed
scratch paths. Everything else in the working tree (pedestrians, traffic, quality
presets, weapons/UI, docs and the v5 map) is committed and pushed to `origin/main`.

## Last verified context

_Last verified: 2026-12-03 against the current working tree (latest commit `fb2a07b` plus the **v5 map ship**: the road-layout remediation pass -
`city.gd`'s derived MERGE concept (`get_merge_points()`, `frame["merges"]`) so the tangential
beltway slip roads stop painting their double-yellow through the gore and the raised
median island stops jutting into the intersection, `city_3d.gd`'s merge paint-mask partners (the
gore opens, the split-way seams stay whole) and its corner-bulb clamp (the raised corner
concrete is clipped to the host legs' real extents instead of pouring a slab onto the grass),
`traffic.gd`'s median-aware lane centres (the beltway's inner lane moved off the median
island), `city.gd`'s parking corridor guard (no slot may stand in a travel lane, including on
a hairpin), `generate_realistic_city.py`'s endpoint-attach pass plus a tangential
race-circuit pit lane (`DEFAULT_MAP_VERSION` 15 → 16, 216 roads / 1031 buildings / 571 floors /
3711 props, re-gated: island 0/0/0/0/0, overlaps 0, MUTCD 0 FAIL / 14 WARN, one connected
road graph at 24/24 routes, `profile_load` TOTAL ~18 s). With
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
`PAINT_LIFT` and the mipmapped car lamp layer), streetlight glow, building-height-scale,
prop-only rebuild, directional edge-light (sun-shadow + headlight/streetlight, actor and
stacked-prop-slice) passes, the
map-load acceleration pass (shared road segment index + paint-mask chunk grid + indexed
junction/median projections), the slow planned junction-turn arcs (approach braking +
Bezier corner sweep + stop-for-obstacle), the driven-car steering-velocity model
(yaw inertia + finite tire grip → drift/spin-out), the physics-driven evasive
traffic swerve (driven-car handoff, off-lane escape band, pure-pursuit re-rail, and the
T-bone speed-up escape that accelerates the threatened car out of a crossing hit),
the bottom-left HUD minimap, the world-space waypoint guide arrow, the `/`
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
`game_ready`), and the rounded sidewalk corner returns (raised corner pours on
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
tracers/trails/impacts and crash bursts are flat quads + CPU particles under `City3D`, so
towers occlude them and the real sun/moon/shadow/street-light passes shade them), the
building-proximity pedestrian spawn weighting (sidewalk spawn spots beside buildings draw
many more recycled walkers than empty blocks, park and coast), and the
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
brawls when punched, HIGH answers gunfire or a sustained (>5 s) gun aim with hostile pistol bullets or fists and fights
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
row can no longer leave a grass notch between the straight strip and the bulb; the tactile
corner band also requires the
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
relief, harder-worn paint and a height-derived normal) while LOW-HIGH keep the original
finish. The
parked-car deformation pass gives loose/frozen parked cars the traffic-car dent system (crash dents with collider
footprints plus squash/crumple, bullet dimples, shove/blast dents; bullet hits on still-parked slots swap in a frozen
dented body via `dent_parked_car`, and the freeing hit dents the spawned slider via a pending dent in `knock_parked_car`).
The parked-car hijack pass adds `hijack_minigame.gd` (window-smash swipe meter + 8-stage pop-the-lock circular dial on F/CAR next to a curb-parked car: `City.steal_parked_car` + `Traffic.spawn_stolen_car` steal the slot into a claimed car on success).
The road-render repair pass fixes the parking-lane paint offset (`_ribbon` now masks at `hw - parking`), unconditional curb-skirt tests near junctions, zero-shoulder helper fillets, lifted continuation patches, narrow-lane corner radii, cleaned-centerline mask corridors, junction-disc floor clipping, capped utility spans with single-wire armless stacks, surface-aware fallen poles/signs on decks, narrow-median paint guard, across-aware manual-zebra parking clearance, and headless-lamp suppression.
The v4 map validation gate ran `DEFAULT_MAP_VERSION` 14 → 15 and shipped the seed-27
candidate (`new_city.json` → `large_city.json`: 218 roads / 1061 buildings / 578 floors /
3823 props with VON FAIR, STARLITE DRIVE-IN, SEAVIEW RESORT, prison and outlets POIs):
round 1 was CONDITIONAL FAIL (two shoreline roads + two boardwalk slabs + ten on-asphalt
props and a 70-sign DNE ring, filed back in `swarm/build_V_validation.md`); the four
generator fixes re-gated to a PASS (island 0, props-on-roads 0, MUTCD 0 FAIL / 14 WARN,
1-component graph 24/24) and the swap shipped.
The 2026-12-07 persistent-hostility pursuit pass makes HIGH-bravery shooters fight to the
death instead of giving up: `retaliate()` drops its `persistent` parameter and the
`shoot_lose_time` / `hostility_time_min/max` timeouts and the out-of-range surrender are
removed (`_hostile_t` is now elapsed fight time, display-only; `debug_info` loses
`hostile_lost_t`). Beyond `shoot_range`, `_advance_shoot` pursues through `_chase_target`
at `_speed * CHASE_SPEED_MULT` (3.2× ≈ 672–992 px/s — faster than a walk, near sprint
pace): free steps validated against walls/water (`soft_spot_clear`) and car footprints
(`car_block_at`, with the on-foot player counted clear so the pursuer can stand on the
target's tile), axis-slide when a step is blocked, and hold ground — still hostile, with no
stall timeout — when fully blocked; a player-driven car simply outruns it. Hostility ends
only when the shooter or the target dies. On holster, `_end_hostility` re-seats the route
under the body (`_reseat_route_to_body`, projected via `_nearest_route_snapshot`, resetting
the sidestep fields) and the walk glides home over the decaying `_shove` instead of
snapping; a car hit holsters the same way before the survivor flees from the impact.
Verified: both scripts parse clean, and a temporary script-driven headless check (chase
step, in-range stand-and-fire, wall-slide, fully-blocked hold, re-seat + glide, silent
holster, dead-target holster, debug_info keys) passed all 8 scenarios.
The 2026-12-07 blast prop-knockdown pass makes dynamite explosions topple street furniture:
`dynamite.gd _apply_damage` now calls `City.knock_props_in_radius(origin, PROP_KNOCK_RADIUS)`
(the same `BLAST_RADIUS` crater as the damage and car-shove zone), which sends every
still-standing prop in `KNOCKABLE_IDS` (streetlights, utility poles, panel signs) through the
existing car knock-over path (`prop.gd knock_over()` → `City.knock_prop_over()` →
`prop_knocked` → `City3D` fallen art), toppling away from the epicenter; palms and avenue
lamps have no fallen version and stay standing, exactly as against cars. The blast's player
and `City` lookups are now null-safe outside `main.tscn`, the new `blast_knock_probe.gd`
headless check covers the radius, fall direction, non-knockable exemptions and repeat
sweeps, and `dynamite_probe3.gd`'s stale `BLAST_SHOW_TIME` assertion was brought back in
line with the shipped 0.1 s flash (both probes run green).
The 2026-12-09 Phase 1 road-overhaul pass adds freeform pavement and raised-island
surfaces (docs/specs/PHASE_1.md): `city.gd` gains the optional schema-v9 `pavements` /
`islands` arrays (validated 3–128-point world-space polygons with material/tint/layer or
surface/color/height/curb, `solid` stored only), add/remove/set/get mutators, reverse-order
hit tests, `surface_probe.gd`, and the shared `clean_surface_polygon` / `surface_bounds` /
`point_in_surface` / `surface_keep` / `row_hits_surfaces` helpers plus the
`get_pavement_maskers()` AABB+polygon cache. `to_dict()` writes v9 and omits empty surface
arrays, so the shipped schema-v8 `large_city.json` and old saves are unchanged;
`erase_at()` now deletes prop → island → building → floor → pavement → crosswalk → road.
`city_3d.gd` builds batched surface tops and island curb skirts (`_build_pavements`,
`_build_islands`, `_poly_skirt`) with asphalt/concrete/brick/grass/gravel materials and
vertical/sloped/flush curbs on the fixed Y stack, masks the road's auto edge paint/center
paint/curb walls where pavement overlaps (`_ribbon` + `surface_keep`), cuts generated
sidewalk rows (`_sidewalk_row_keep` + `row_hits_surfaces`), and rejects foliage inside the
exact pavement/island polygons. `map_editor.gd` adds the Pave/Isle tools (two button rows,
shortcuts 6/7) with rectangle drag, polygon click-draw, material/surface/tint/height/curb
panels, view-culled outlines/ghosts and eraser highlights. Verified: `surface_probe.gd`
prints PASS, a temporary headless City3D build with four pavement materials and all three
island curbs built in 47 ms, `profile_load.gd` on `large_city.json` still builds with no
errors, and `--check-only` parses `map_editor.gd`.

Update the **Last verified** line in `AGENTS.md` and append the pass here whenever the
tree is re-verified._
