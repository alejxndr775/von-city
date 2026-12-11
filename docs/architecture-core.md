# Architecture — Core invariants

Ownership, rebuild flow, coordinates, island/shoreline rules and code style.
Read this before changing how data, builds or world space work.

Part of the Von City agent docs; the index lives in `AGENTS.md`. Read only the
module your task needs, and trust the code over stale prose. Rule cross-references
like "see the ... rule" may point into a sibling module under `docs/`.

- **2D owns gameplay, 3D owns visuals.** Collision and game logic stay on `Node2D`
  (`city.gd`, `building.gd`, `prop.gd`, `player.gd`, `car.gd`); visible city geometry is
  built only by `city_3d.gd`. Do not add visible world drawing to the 2D city node.

- **Keep footprints in sync.** When changing a building/prop/road shape, update both the
  2D collision and the 3D mesh. The code comments call out 1:1 alignment.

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

- **GDScript style.** Tabs for indentation; typed variables and returns where practical;
  `snake_case` members; `##` doc comments and inline comments explaining *why* and citing
  the Scratch original. Match the surrounding style instead of reformatting.

- **Scenes and resources.** Keep `.uid` files. Avoid hand-editing `.godot/` or imported
  binary artifacts. New scripts should keep the extensive header comments that describe
  intent and invariants.

- **Input.** Desktop/gamepad bindings are read directly in scripts with `Input.…` calls.
  The controls table in `docs/controls.md` is the player-facing reference; the on-screen
  HUD info text was removed. Update that file and the touch guidance in the same pass
  as any control change.

- **Physics/renderer.** Jolt Physics and GL Compatibility are intentional. Test rendering
  changes in the real game, not only headless (3D visuals need a GPU context).
