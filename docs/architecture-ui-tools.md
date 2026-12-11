# Architecture — UI and developer tools

Map-editor overlay, pause/blur/map, dev inspect, building-texture export and the
weapon wheel. Read this before touching HUD controls, the editor or dev tooling.

Part of the Von City agent docs; the index lives in `AGENTS.md`. Read only the
module your task needs, and trust the code over stale prose. Rule cross-references
like "see the ... rule" may point into a sibling module under `docs/`.

- **The map editor draws only what is on screen.** Custom `_draw()` commands are not
  culled individually, so `map_editor.gd._draw()` builds a `_view_world_rect()` and rejects
  off-screen buildings, floors, props, roads, crosswalks and the Phase 1 pavement/island
  polygons itself; props are skipped entirely once they are sub-pixel. Without this the shipped island submits ~14k overlay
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

- **The map editor's seven tools use two button rows.** `Tool` is
  `ROAD, BUILDING, FLOOR, PROP, ERASER, PAVEMENT, ISLAND` (shortcuts 1–7; `_tool_buttons`
  is still appended in enum order so `_set_tool`'s index check works). Pavement/island
  panels mirror the floor flow: rectangle drag or click-preset, plus a polygon mode with
  click-first-point / double-click / Enter finishing, Ctrl+Z undo and Esc/RMB cancel.
  Pavement exposes material + tint; island exposes surface, colour, height and curb
  (`Solid` is disabled with a Phase-4 tooltip). Both stamp through
  `City.add_pavement()` / `add_island()` and keep the points on an invalid outline. The
  eraser delegates to `City.erase_at()`, whose order is prop → island → building → floor →
  pavement → crosswalk → road; `_highlight_hovered()` follows the same order.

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
  dict may carry an optional `texture` folder (`user://` path, machine-local, written into
  `City.to_dict()`; `from_dict()` restores it, schema v8 and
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
