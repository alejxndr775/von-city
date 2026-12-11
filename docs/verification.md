# Verification notes

Part of the Von City agent docs; the index lives in `AGENTS.md`. Read only the
module your task needs, and trust the code over stale prose. Rule cross-references
like "see the ... rule" may point into a sibling module under `docs/`.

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
   not trigger it; a second threat immediately after the dodge is suppressed by the
   cooldown. Head look:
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
   not drop the gun and flee when hit; it fights until one of you dies — leaving
    `shoot_range` must only make it chase you (faster than a walk, sliding along walls and
    cars when a step is blocked), never holster, and a car hit must end the fight with it
    fleeing from the impact.
   Fist combat: switch to weapon `1` and punch a walker — LOW flees, MED and HIGH turn and
   brawl, throwing visible jabs that subtract player HP. Punch a MED brawler down past 30 %
   health: it must lose its nerve and run. Punch a HIGH brawler down: it must keep fighting
   (never loses nerve), and killing it must pop out/remove the body and spawn a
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
   save / restart. A slow nudge below 1400 px/s must still behave as an ordinary solid prop.
   Dynamite blast: place a stick beside a streetlight, utility pole or panel sign and detonate
   — every knockable prop inside the blast crater must topple away from the epicenter (2D
   footprint retired, fallen art swapped in) while palms and avenue lamps stay standing, and
   the blast's fallen state must also survive an `F5` save / restart. The headless check is
   `blast_knock_probe.gd`.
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
   ship working tree the measured headless `TOTAL` for the 1× `large_city.json` is ~19 s
   (216 roads / 1,031 buildings / 571 floors / 3,711 props, 341 junctions / 629 zebras /
   81 median runs, 29 merges / 15 seams, 2,100 parked-car slots) and
   `road_path_probe.gd` reports a single connected graph (870 nodes / 1167 edges) with 24/24 routes. The
   frame line prints COUNTS, not timings, in every field:
   `PROF frame roads=216 segidx=157080 junc=341 merge=29 seam=15 zebra=629 median=81 ms=1323(...)`.
   For traffic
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
   stay round across the curve, no grass hairline runs along the fillet/strip seams, and the
   band stops cleanly at the tangent points instead of painting across the zebra.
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
   with `chrome://gpu` and a 60 s warm-up. `--simulate` replays the worst spot at the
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
   panel must switch to `BUILDING #…` (footprint/height/faces/texture state) and a cyan footprint outline with one a→b tick per wall must mark it. Left-click:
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
