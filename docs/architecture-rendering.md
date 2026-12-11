# Architecture — Rendering and performance

Actor/prop lighting and rims, shadow range, camera near plane, quality presets,
render scale, shader detail paths, batching and the low-end frame budget. Read
this before changing visuals, materials, lights or perf knobs.

Part of the Von City agent docs; the index lives in `AGENTS.md`. Read only the
module your task needs, and trust the code over stale prose. Rule cross-references
like "see the ... rule" may point into a sibling module under `docs/`.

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

- **Per-object light cap.** The Compatibility renderer shades at most
  `rendering/limits/opengl/max_lights_per_object` omnis and (separately)
  `…/max_renderable_lights` positional lights per frame (the engine defaults are 8
  and 32) and drops the rest, which makes light pools pop as the camera moves. The
  project sets them to 64 and 80 to cover the HIGH preset's 56 simultaneous
  streetlamps plus `traffic.gd`'s 8 lit cars (2 spots each) and the player car; raise
  the settings whenever either budget grows, or the pools will flicker.

- **Streetlight glow.** `city_3d.gd` collects each `streetlight` prop's sl-3 lens centre
  while batching props (no per-lamp nodes), then seats a persistent real `OmniLight3D`
  pool on **every** head whose pool can reach the view. Selection starts from the live
  view centre (`player.render_distance_radius()`: half-diagonal of the visible world rect
  plus a margin, centred on the player + `Camera2D` look-ahead) and adds the lamp's own
  `STREET_LIGHT_RANGE` plus `STREET_LIGHT_SELECT_PAD` (one selection interval of view
  motion: drive speed or an aim-camera pan). A lamp covers 3120 px of road, so a head
  that is still off screen would otherwise fade its pool in **inside** the view; the pad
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
  authored heights × `BUILDING_HEIGHT_SCALE` (up to ~2850 px), so the camera at the standing / slow-car /
  running hover heights (~2.3k–4.2k) can sit at or just above a tall roof. The old
  `_cam.near = dist * 0.5` cut through that roof and the upper wall: a painted wall then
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
