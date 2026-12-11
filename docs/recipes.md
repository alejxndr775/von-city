# Common change recipes

Part of the Von City agent docs; the index lives in `AGENTS.md`. Read only the
module your task needs, and trust the code over stale prose. Rule cross-references
like "see the ... rule" may point into a sibling module under `docs/`.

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
  the map data is authored in (all gameplay/visual coast code reads `CityLayout.island_polygons()` /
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
