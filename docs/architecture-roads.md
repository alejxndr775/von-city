# Architecture — Roads, sidewalks and props

Road geometry, shoulders, parking, medians, merges, seams, junctions,
sidewalk/tactile/floors, prop pipeline and street furniture. Read this before
touching `city.gd`, `city_3d.gd`, the road shaders or the generators.

Part of the Von City agent docs; the index lives in `AGENTS.md`. Read only the
module your task needs, and trust the code over stale prose. Rule cross-references
like "see the ... rule" may point into a sibling module under `docs/`.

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
  dented body at the same pose (`dent_parked_car`, hidden batch via the `parked_car_hidden`
  signal, slot stays solid and un-knocked; capped by `MAX_DENTED_PARKED`) that goes live with its damage when
  rammed. Never let the visible car and the 2D blocker come from
  separate lists, and never place slots from a radial junction test alone.
  A slot's bay offset is measured from the centreline point at the slot's OWN
  arclength, but the rendered asphalt and the AI lanes are the WHOLE corridor,
  so a slot must also be rejected when it lands inside ANY same-grade road's
  travel carriageway — including another leg of the SAME road on a hairpin,
  where the outer loop's bay centre falls inside the inner loop's lanes (that
  put three cars in the middle of the coastal drive's hairpin). The guard uses
  the shared segment index (`_project_roads_at`), one query per slot.

- **The shipped map is generated with land and graph checks.** `generate_realistic_city.py`
  reserves parks/stadium/airport/circuit/ponds before district streets, rejects roads and
  floors that enter those grounds, clips road centerlines to the island and trims clipped
  ends by the asphalt half-width, rejects building perimeters sampled every ~550 px against
  roads, gives airfield pavement to `floors` instead of the traffic graph, and prunes street
  components that never join the main network. Keep those checks when adding a district or
  landmark; run `eyesore_audit/audit_island.py` plus the overlap/prop audits and
  `road_path_probe.gd` (expect one connected graph, 24/24 routes) before shipping. The
  legacy `generate_large_city.py` is not the shipped-map source.
  **Every urban road tip must end at a real junction.** `attach_dangling_tips()`
  runs after the access roads and before the buildings (the road index is rebuilt
  afterwards so the building-perimeter clearance sees the new geometry): for each
  urban-role tip it either SNAPS onto the nearest road (within 2.5k), EXTENDS to
  it (within 12k, with the island / reserved-ground / shore / POI / beltway guards
  resampled along the run like `add_road()` does), TRIMS the road back to its last
  real connection, or DELETES the road when nothing is left. Rural / farm /
  settlement / ramp / racetrack / airport roles are exempt — a farm lane may fade
  into a field, but a city street may not stop in open grass. The pass sweeps to
  stability (a trim can expose a new dangling tip) and is fully deterministic:
  the same seed must regenerate the map byte-identically. Keep that property —
  the shipped map is a pure generator output with no hand edits.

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

- **Freeform pavement and islands are appearance layers, never road data.** Phase 1 of
  the road overhaul (docs/specs/PHASE_1.md) adds `City.pavements` / `City.islands`:
  world-space polygons with `material`/`tint`/`layer` or `surface`/`color`/`height`/`curb`
  (`solid` is stored only). They never enter `_road_frame`, junctions, crosswalks,
  medians, parking, routing or collision. `city_3d.gd` builds their tops through
  `_build_pavements` / `_build_islands` (batched like every other flat surface) and
  `_poly_skirt` for the island curb. Y order is fixed: pavement
  `PAVEMENT_Y_BASE` (~10.6) sits above the whole grade road stack and below crosswalks;
  islands start at `ISLAND_Y_BASE` (~28, just above generated sidewalks), and a `flush`
  island lays its top at `ROAD_Y_BASE + 0.5` with no skirt. Pavement is a **mask source**
  for the derived road finish: `_ribbon` multiplies its edge/center paint and curb-wall
  masks by `CityLayout.surface_keep()`, and `_sidewalk_row_keep` cuts any 60 px sidewalk
  row whose band touches a pavement (`CityLayout.row_hits_surfaces`). `_build_foliage`
  rejects candidates inside the exact pavement/island polygon (never an AABB-only test).
  The shared geometry lives in `city.gd` (`clean_surface_polygon`, `surface_bounds`,
  `point_in_surface`, `surface_keep`, `row_hits_surfaces`); `get_pavement_maskers()` caches
  the AABB+polygon list on `hash(pavements)`. Keep every surface flat geometry in the
  normal `_emit_batch()` path and do not add `_build_pump()` inside the per-edge skirt
  loop.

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
  (`_build_junction_fillets`) also builds the raised sidewalk corner, because it already owns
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
  **The corner square is clipped to the host legs' real extents.** The base
  square `sq` used to be poured whole, so its outer-outer corner (roughly
  `o / sin(gap_angle)` from the junction) could land far past the end of a
  short stub or an oblique leg and pour a full-strip-width rectangle of
  concrete onto the grass — the "floating slab with a hard shadow edge" the
  player saw at road ends. `_corner_sidewalk_patch` now clips it against
  each leg's end plane (Sutherland-Hodgman, `_clip_poly_halfplane`) and caps
  each leg's reach to the fillet tangent + the `need` margin, so the concrete
  matches the compact asphalt round. The clip is a **union** of the two legs'
  half-planes, not an intersection: an intersection strands the THROUGH road's
  trimmed strip rows (a stub ending at x=600 would cut ~700 px of grass notch
  out of the crossing road's sidewalk). Keep the union, and keep each margin
  strip clipped only by its OWN leg's end plane (the margins must still cover
  the rows the bite trim dropped).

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

- **Tangential merges are a derived concept, never junctions.** `city.gd.get_junctions_for()`
  deliberately skips every segment pair whose crossing angle is under 20 degrees
  (`|cross| < 0.342`): OSM splits a straight street into one way per block, so
  collinear ways only touch end-to-end mid-block, and stamping a disc there
  would cut zebras, stop bars and fillets into a straight road. The price is
  that a slip road that MERGES tangentially into the beltway (the eight gateway
  interchanges) gets **no junction disc at all** — which used to leave the host
  road's double-yellow painting straight through the gore, the ramp's paint
  running on into the highway, and the raised median island continuing past the
  merge mouth as a spike in the middle of the intersection. `get_merge_points()`
  owns exactly that skipped band (8-20 degrees) and returns
  `{pos, host, join, dir, host_dir, angle, half, join_half, layer}` per merge;
  the frame exposes it as `frame["merges"]` (DERIVED — never stored in the
  schema, `to_dict`/`from_dict` untouched, `DEFAULT_MAP_VERSION` untouched).
  Two rules keep it honest: a merge needs the host to CONTINUE through the
  nose (`_merge_host_continues()` — the beltway is authored as ~32 separate segment
  roads that touch end to end, and those seams must NOT become merges), and the
  joining road must actually END there (a road that passes through is a
  crossing, not a merge). Merges must NOT produce zebras, stop bars, turn arms,
  fillets or junction discs — a merge is not an intersection. The consumers are
  the median splitter (`_median_blocks` blocks the island around a merge nose)
  and the paint pass (`city_3d.gd` adds the merge partner to the ribbon's mask
  roads so `_marking_keep` opens the gore). Do NOT switch the whole paint mask
  over to the `near_roads` superset to solve this — that gaps the paint across
  every split-way seam and along parallel carriageways.

- **Divided avenues split the AI carriageway at the median.** A road with
  `divider == "median"` carries a raised island that owns
  `CityLayout.MEDIAN_CLEAR_HALF` per side, so the painted carriageway is two
  separate carriageways (the shader clears the centre line and the centre tire
  wear inside `median_half`). `traffic.gd._lane_centers()` must compute its
  lane centres the same way: the undivided formula put the beltway's inner
  lane at 240 px — i.e. driving on the island and its skirt. Keep
  `_lane_centers()`, `swerve_bounds()` and the shader's `median_half` in
  agreement, and keep the inner lane centre inside the swerve band
  (`MEDIAN_CLEAR_HALF + 130`).

- **End-to-end street joints are SEAMS, and they get a wedge fill.** A street
  split into pieces (the beltway is 32 pieces, OSM splits a block per way)
  meets itself end-to-end at a bend. `get_junctions_for()` skips every
  crossing under 20 degrees, so such a joint gets **no junction disc** — and
  `sample_curve()` uses the CHORD direction as the end tangent, so the two
  pieces meet at up to ~15 degrees of kink. Two butt-ended ribbons then leave
  a wedge of bare ground cutting across the road (the loudest case is the
  beltway's piece joints). `city.gd.get_seam_points()` derives that list
  (`frame["seams"]`, DERIVED — never stored in the schema) and
  `city_3d.gd._build_seam_patches()` pours the mitered wedge with the same
  plain-asphalt material and Y convention as the junction continuation
  patches. Three rules keep it honest:
  - the seam entry's `"a"` must be the **ARRIVAL** leg (the road that ENDS
    at the node) and `"b"` the **DEPARTURE** leg, because the patch fills
    the sector "ahead of A, behind B"; the leg table is built in road order,
    so the roles must be normalized explicitly or half the patches land on
    the wrong side of the joint;
  - the endpoint tangent must skip duplicate samples —
    `sample_curve()` can emit the control point twice, and a zero-length
    tangent silently drops that road from the leg table (41 of the shipped
    roads have a duplicated first sample; use `CityLayout._leg_dir()`);
  - a seam must NOT create a junction disc, a zebra, a stop bar, a fillet or
    a paint mask — it only fills a ground-shaped hole with road-coloured
    asphalt. A kink at or above 20 degrees already stamps a real disc whose
    continuation patch owns the wedge.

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
  or triplanar projections smear vertically. The palette values go to the shader as the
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
  runs up through the topmost arm slice (`STREET_POLE_TOP_LAP`) so the head is attached.
  The cobra head art (`sl-3`, which already includes the arm; custom stacks may still layer `sl-2`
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

- **Fast cars and dynamite flatten streetlights, utility poles and signs.** A car contacting a
  `streetlight`, `utilitypole` or panel-sign prop at `car.gd PROP_KNOCK_SPEED` (1400 px/s)
  or faster calls
  `prop.gd knock_over()` instead of bouncing: the prop retires its 2D footprint,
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
  Dynamite blasts reuse exactly this path over a radius: `dynamite.gd _apply_damage` calls
  `City.knock_props_in_radius(origin, PROP_KNOCK_RADIUS)` (the same `BLAST_RADIUS` crater as
  the damage / car-shove zone), which topples every still-standing prop in `KNOCKABLE_IDS`
  away from the epicenter through `prop.gd knock_over()`. Palms and avenue lamps have no
  fallen art and stay standing, same as against cars.
