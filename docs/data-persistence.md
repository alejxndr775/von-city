# How data and persistence work

Part of the Von City agent docs; the index lives in `AGENTS.md`. Read only the
module your task needs, and trust the code over stale prose. Rule cross-references
like "see the ... rule" may point into a sibling module under `docs/`.

- **Default world:** `large_city.json`, loaded from `res://` when no current save exists.
- **Player/editor save:** `user://von_city_map.json` (Windows: under
  `%APPDATA%\Godot\app_userdata\<project user dir>\`). The map editor saves with **F5** and
  loads with **F9**; the game also loads it automatically on boot.
- **Versioning:** `city.gd` stamps `_meta.map_version` (currently `DEFAULT_MAP_VERSION = 16`,
  raised for the shipped v5 map: 216 roads / 1031 buildings / 571 floors / 3711 props with
  VON FAIR, STARLITE DRIVE-IN, SEAVIEW RESORT, prison and outlets POIs; `generate_realistic_city.py`
  `MAP_VERSION` is 16 to match. The v5 map is the v4 geometry plus the generator's
  endpoint-attach pass (every urban road tip now ends at a real junction instead of in
  open grass) and a tangential race-circuit pit lane; re-gated to PASS with island 0/0/0/0/0,
  overlaps 0, MUTCD 0 FAIL / 14 WARN and one connected road graph at 24/24 routes, and the
  candidate replaced the shipped `large_city.json`) and writes schema `version: 9`.
  A save older than
  `DEFAULT_MAP_VERSION` is backed up to
  `von_city_map.json.pre_v<version>.bak` rather than deleted, so a new shipped map is not
  hidden by an old save. Bump `DEFAULT_MAP_VERSION` when the shipped default city
  changes shape.
- **Map schema:** top-level `version`, `roads`, `buildings`, `floors`, `props`,
  `crosswalks`, `_meta`, plus the optional Phase 1 surface arrays `pavements` and
  `islands`. `city.gd` `to_dict()` / `from_dict()` are the source of truth;
  missing keys are normalized to defaults for older saves. A building entry may carry an
  optional `texture` folder (dev-mode wall texture, `user://` path; see
  `building_texture.gd`); it is written only when set, so older saves and the shipped map
  are unchanged.
- **Freeform surfaces (schema v9):** `pavements` entries are `{points, material, tint?,
  layer?}` and `islands` entries are `{points, surface, height, curb, color?, solid?}`.
  `points` are world-space `[x, y]` outlines (3–128 vertices, validated by
  `clean_surface_polygon`: no duplicate closing point, no self-crossing, area and
  triangulation gates). Both arrays are omitted from `to_dict()` when empty, so an old save
  or the shipped map round-trips unchanged. The shipped `large_city.json` is still schema
  v8 and loads with empty surface arrays; `DEFAULT_MAP_VERSION` stays 16 because the
  shipped map content did not change. `city.gd` owns the data and maskers; `city_3d.gd`
  builds the meshes; surfaces never enter road/junction/routing/collision math.
- **Road model:** each road is an open control-point path with `points`, `width`, per-point
  `sharp`, plus `lanes`, `center`, `divider`, `sidewalk`, `sidewalk_w`, `parking` (bay width
  per curb; `width` already includes both bays) and the direction/layer keys. Sidewalks,
  lane paint and medians are derived at build time; junctions and automatic crosswalks (with
  stop bars that gap the median band on divided avenues) are computed from crossings.
