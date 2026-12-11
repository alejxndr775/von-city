# Road surface system — implementation specs

**Status: Phase 1 implemented; Phases 2–4 proposed.** These files describe the
pavement / island / paint layer for Von City. Phase 1 (freeform `pavements` /
`islands`, schema v9, mask-source behaviour and the editor Pave/Isle tools) is
in the current code; the later phases are still design documents. When a phase
ships, update the matching
sections of `docs/architecture-roads.md`, `docs/architecture-ui-tools.md`,
`docs/data-persistence.md`, `docs/file-map.md`, `AGENTS.md` and
`docs/changelog.md` in the same change.

## Phase order

| Phase | File | Adds | Depends on |
| --- | --- | --- | --- |
| 1 | [PHASE_1.md](PHASE_1.md) | **Shipped.** Freeform pavement polygons, raised island/curb polygons, surface masking of auto paint and sidewalks | — |
| 2 | [PHASE_2.md](PHASE_2.md) | Manual paint strokes / areas / stamps, road paint modes, bake-to-strokes | Phase 1 |
| 3 | [PHASE_3.md](PHASE_3.md) | Aprons / curb cuts, parking areas with stall paint and parked cars | Phases 1–2 |
| 4 | [PHASE_4.md](PHASE_4.md) | Roundabout / taper helpers, solid islands, decal and text paint | Phases 1–3 |

Phases are sequential. Each phase must leave the shipped `large_city.json`
loadable and visually unchanged, and must not break old saves.

## Core decision

Roads stay the authority for **motion and semantics**:

- lanes, one-way direction, junctions, merges, seams, medians
- AI traffic, pedestrian routes, pause-map routing
- curb parking bays and the existing road-derived parked-car slots
- auto zebra crossings and stop bars

The new layers own **appearance and composition**:

- `pavements` — freeform flat paved surfaces
- `islands` — freeform raised sidewalks / curbs / medians
- `paint` — explicit road markings
- `aprons` — curb cuts / driveways
- `parking_areas` — stall rows and lot cars

A curve road can still generate asphalt, curbs and paint. Freeform shapes can
also exist without a road. The bridge between the two is:

1. **Pavement as a mask source** — an overlapping pavement polygon opens the
   road's auto edge paint, curb and generated sidewalk at that spot.
2. **Road paint modes** — `auto`, `manual`, `none` per road.
3. **Bake commands** — turn a road's ribbon into pavement, and its shader paint
   into editable strokes.

Do not make pavement the source of truth for traffic. Do not add visible drawing
to `city.gd`.

## Shared invariants

- **2D owns gameplay, 3D owns visuals.** New surface data lives in `city.gd`;
  the meshes are built only by `city_3d.gd`.
- **Rebuilds are signal-driven.** Layout/surface edits end in
  `City._notify_changed()` (`map_changed`). Paint-only edits end in
  `City._notify_paint_changed()` (`paint_changed`) so a brush stroke never
  re-runs the road-ribbon pass. Prop-only edits keep `props_changed`.
- **Batch everything.** New flat geometry must go through `_emit_batch()` /
  `_batch_flush()` so it inherits the per-material, per-24k-cell frustum
  culling. Never create one `MeshInstance3D` per stroke or polygon.
- **Y layers are fixed.** See the table below. Do not solve z-fighting by
  lifting actors or by drawing transparent decals with depth testing off.
- **Polygons are world-space 2D points.** Store `[x, y]` arrays in JSON, use
  `Vector2` in memory. Validate with `CityLayout._signed_area()` and
  `Geometry2D.triangulate_polygon()`; reject self-crossing or tiny outlines.
- **No collision by default.** Pavement, paint and generated sidewalks are
  visual/walkable. Islands get an explicit `solid` opt-in in Phase 4.
- **Schema version.** Phase 1 raises `to_dict()["version"]` from `8` to `9`.
  Phases 2–4 add optional keys without another bump. `DEFAULT_MAP_VERSION` is
  the shipped-map content version and only changes when `large_city.json`
  itself changes.
- **Optional keys are omitted when empty/default.** This keeps the shipped map
  byte-comparable and old saves small.
- **Performance budget.** Surface/paint data is static. The target is no
  per-frame cost at gameplay zoom beyond the existing batched draws. A paint
  edit should rebuild in well under 100 ms for a typical junction; a full map
  with hundreds of paint objects should not add more than a few hundred
  milliseconds to a cold build.

### Y stack at grade

| Layer | Constant / expression | Typical Y | Notes |
| --- | --- | --- | --- |
| Ground | `GRASS_TOP` | 0 | grass/sand |
| Road asphalt | `ROAD_Y_BASE + sublevel` | 2.0–10.0 | `ROAD_STACK_BUDGET` = 8, 16 sublevels |
| Pavement | `PAVEMENT_Y_BASE` | 10.6 | above the whole grade road stack |
| Manual paint | `PAINT_Y_BASE` | 11.6 | below crosswalks |
| Crosswalk paint | `ROAD_Y_BASE + top_sub + CROSSWALK_LIFT` | ~13.5 | existing |
| Sidewalk / island top | `SIDEWALK_Y` / `ISLAND_Y_BASE` | 26 / 28 | islands sit just above generated strips |
| Tactile bands | `SIDEWALK_Y + TACTILE_LIFT` | 32 | existing |
| Actor quads | `PARKED_CAR_Y` / actor base | 70 | never move these for paint |

Bridges keep `layer * LAYER_Y_STEP` above grade. Pavement is grade-only in
Phase 1; Phase 2 paint can follow an island or pavement top.

## Shared geometry helpers

Put these in `city.gd` as static functions so the renderer, editor and headless
probes all use the same math:

```gdscript
static func clean_surface_polygon(points: Array,
        min_area: float = 5000.0) -> PackedVector2Array
static func surface_bounds(poly: PackedVector2Array) -> Rect2
static func point_in_surface(p: Vector2, poly: PackedVector2Array) -> bool
static func surface_keep(p: Vector2, maskers: Array, fade: float) -> float
static func row_hits_surfaces(p: Vector2, u: Vector2, half_w: float,
        maskers: Array) -> bool
```

`maskers` entries are `{"points": PackedVector2Array, "bounds": Rect2}`.
`surface_keep()` returns `0` inside a polygon and a smoothstep ramp to `1`
within `fade` px outside it. `row_hits_surfaces()` tests the row centre and both
edges against the polygons.

## File touch map

| File | Role in the system |
| --- | --- |
| `city.gd` | Data, validation, save/load, erase priority, surface queries, derived paint/stall lists, apron spans |
| `city_3d.gd` | `_build_pavements`, `_build_islands`, `_build_paint`, materials, curb skirts, masks, `Paint` node, rebuild signals |
| `map_editor.gd` | New tool tabs, polygon/stroke input, ghosts, outliner, bake actions |
| `road_asphalt.gdshader` | `edge_on` / `wear_on` (Phase 2), existing lane paint stays |
| `road_paint.gdshader` (new) | Manual paint: solid, dash, hatch, chevron |
| `crosswalk.gdshader` | Reference for paint grain/wear; not replaced |
| `docs/*` | Update when the phase ships |

## Definition of done for every phase

- A headless probe loads the shipped map, exercises the new data, saves and
  reloads it, and exits 0.
- The editor can create, inspect and erase the new object type.
- The shipped map still loads with no new warnings, and `large_city.json` is
  unchanged unless the phase deliberately edits it.
- `git diff` contains no `.godot/` or imported-binary changes.
- The docs named above are updated, including a `docs/changelog.md` entry.
