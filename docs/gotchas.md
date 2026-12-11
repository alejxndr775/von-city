# Gotchas

Part of the Von City agent docs; the index lives in `AGENTS.md`. Read only the
module your task needs, and trust the code over stale prose. Rule cross-references
like "see the ... rule" may point into a sibling module under `docs/`.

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
