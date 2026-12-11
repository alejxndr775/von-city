# AGENTS.md — Von City [Prototype]

**Von City** is a top-down, open-city action sandbox prototype built with **Godot 4.7.2**
(GDScript, GL Compatibility renderer, Jolt Physics): a procedurally generated island
metropolis you roam on foot or in traffic cars, fight through with fists, guns and
dynamite, and edit live with a built-in runtime map editor.

This file is the **entry point and documentation index**. It is deliberately surface-level
so it stays cheap to read. The detailed rules, file map, recipes and verification steps live
in modular files under [`docs/`](#documentation-index) — load only what the task needs.

_Last verified: 2026-12-11 against the current working tree (the v5 map ship —
`DEFAULT_MAP_VERSION` 16: 216 roads / 1,031 buildings / 571 floors / 3,711 props —
the persistent-hostility pursuit pass: HIGH shooters chase an escaping player instead
of giving up, and the blast prop-knockdown pass: dynamite explosions topple knockable
street furniture inside the blast crater), plus **Phase 1 of the road overhaul** (schema v9
optional `pavements` / `islands` polygons built by `city_3d.gd`, pavement-as-a-mask-source
for auto edge paint / curb walls / generated sidewalk rows, foliage rejection, and the
editor's Pave/Isle tools; see [docs/specs/PHASE_1.md](docs/specs/PHASE_1.md)). The same
pass removed vestigial build/analysis scratch (`swarm/`, agent-audit folders, throwaway
probes, duplicate import maps) and extended `.gitignore`. The full pass-by-pass build
history is in [docs/changelog.md](docs/changelog.md)._

## What this game is

**Von City** is a top-down, open-city action sandbox prototype built with **Godot 4.7.2**
(GDScript, GL Compatibility renderer, Jolt Physics). It is a GTA-style playground: roam a
large procedurally generated island metropolis on foot or in traffic cars, fight with fists
and guns, and edit the city live while playing.

Key characteristics:

- **2D gameplay, 3D presentation.** Player, collision, traffic and HUD are 2D; the city,
  buildings, props, water and shadows are real 3D meshes. A perspective `Camera3D` sits
  straight down and north-up on foot and in a car alike, so 1 world unit in 2D equals 1 unit
  in 3D (2D `(x, y)` → 3D `(x, z)`, height is 3D `y`) and the views stay aligned. See
  `city_3d.gd` and `actor_3d.gd`.
- **Hands-on sandbox.** Walk/sprint, aim with the mouse, punch, and use pistol / AK-47 /
  dynamite. Cars drive a procedural traffic system; you can enter a slow car and drive it.
  Many urban streets have a parallel-parking bay on each curb with dense parked cars (solid
  obstacles to the player, traffic and bullets); roads without bays stay narrow. REDNECK pedestrians walk both sidewalks
  (one-way per strip, keeping right) and cross at
  the zebra crossings.
- **Large single island.** An imported island outline (`island_shape.svg`) with beaches,
  coastal water, a compact downtown, beltway interchange gateways, older suburbs,
  industrial port, regional airport, road circuit, coastal villages and large rural belts.
- **Day/night cycle** (default 20 real minutes per in-game day), real sun/moon shadows,
  genuine car headlights and warm streetlight pools at night. Actor sprites add a stylized
  inner edge light on the side facing the current key light (warm at noon, orange at dusk,
  cool blue under moonlight), suppressed while the actor stands in a building shadow and
  warm-tinted by nearby headlights or street lamps.
- **Built-in runtime map editor** for roads (curved/spline with lanes, medians, sidewalks,
  crosswalks), buildings, floor slabs, freeform pavement / raised-island polygons and
  slice-stacked props. Maps save to `user://`.
- **Multiple targets.** Export presets exist for Windows, Android and web; the web build can
  be packaged into one self-contained HTML file.
- **Scratch lineage.** Several systems are ports of Scratch projects (`Actors.sprite3`,
  `ObjectEditor.sprite3`, the `assets/objects/*.txt` slice lists). Comments frequently cite
  the original Scratch behavior; preserve that context when editing.

## Quick start

| Goal | Command / action |
| --- | --- |
| Open in editor | Open `project.godot` with Godot **4.7.2** (bundled: `Godot_v4.7.2-stable_win64.exe`). |
| Play from editor | Run the project; `title_screen.tscn` is the main scene. Press **Start**; the title stays up with a loading bar until the city build completes, then `main.tscn` becomes the scene. |
| Play from CLI | `Godot_v4.7.2-stable_win64.exe --path .` |
| Play prebuilt Windows build | `Von City [Prototype].exe` (may not exist in a fresh clone; it is gitignored). |
| Build single-file web game | `build-von-city-html.bat` → writes `von-city.html` (requires Python 3; see below). |
| Profile map load headless | `Godot_v4.7.2-stable_win64.exe --headless --path . --script res://profile_load.gd -- res://large_city.json` (defaults to `detroit_downtown.json`; the trailing path overrides it) |
| Benchmark FPS (windowed) | `Godot_v4.7.2-stable_win64.exe --path . res://fps_bench.tscn` (add `-- --night` for the lit pass; see `fps_bench.gd`) |
| Benchmark a weak Chromebook-class device | `Godot_v4.7.2-stable_win64.exe --path . res://lowend_bench.tscn` (1366x768, auto/low preset, CPU+GPU cost split, memory gate, `-- --simulate` to feel the pacing; see `lowend_bench.gd`) |
| Force a quality preset | Append `-- --quality low\|medium\|high\|extreme` to any run (a pure preset: saved custom tweaks are ignored for that run). In the normal game the profile is chosen on the title screen (**Settings** → Auto / Low / Medium / High / Extreme) and saved to `user://von_city_settings.cfg`; the same panel exposes every profile knob (render resolution, shader detail, shadows, shadow map size, prop shadows, edge light, palm sway, traffic/pedestrian density, streetlight and car-headlight budgets, water detail, minimap/rim refresh, physics rate) as an override of the selected profile, also saved there. Auto-detection (Web export / weak Intel-Mali-Adreno GPU / ≤2 cores / <5 GB RAM → LOW; ≤4 cores or <9 GB → MEDIUM; otherwise HIGH; never Extreme — it is opt-in only) only runs for **Auto**. |
| Traffic sanity probe | `Godot_v4.7.2-stable_win64.exe --headless --path . --script res://traffic_probe.gd` |
| Blast prop knockdown probe | `Godot_v4.7.2-stable_win64.exe --headless --path . --script res://blast_knock_probe.gd` |
| Surface/pavement probe | `Godot_v4.7.2-stable_win64.exe --headless --path . --script res://surface_probe.gd` |
| Pause-map A* probe | `Godot_v4.7.2-stable_win64.exe --headless --path . --script res://road_path_probe.gd` (add `-- res://detroit_downtown.json` for Detroit) |

Python helpers require Python 3; `preview_large_city.py` additionally needs Pillow.
The `.bat` build script looks for `Godot_v4.7.2-stable_win64.exe` next to itself, then
`GODOT_EXE`, then `godot` on `PATH`.

## Documentation index

All detail lives in `docs/`. Start with the module that matches the task, and follow its
links only when needed.

| If you need to… | Read |
| --- | --- |
| Find any script, scene, asset, tool or output | [docs/file-map.md](docs/file-map.md) |
| Change input, HUD controls or touch behavior | [docs/controls.md](docs/controls.md) |
| Touch save/load, the map JSON or the default world | [docs/data-persistence.md](docs/data-persistence.md) |
| Change data ownership, rebuild flow, coordinates, island rules or code style | [docs/architecture-core.md](docs/architecture-core.md) |
| Change roads, sidewalks, junctions, parking, props or street furniture | [docs/architecture-roads.md](docs/architecture-roads.md) |
| Design or implement the planned freeform pavement / island / paint system | [docs/specs/README.md](docs/specs/README.md) (proposed, not implemented) |
| Change pedestrians, traffic, driving, crash damage or engine/wind audio | [docs/architecture-actors.md](docs/architecture-actors.md) |
| Change lighting, shadows, shaders, quality presets, batching or performance | [docs/architecture-rendering.md](docs/architecture-rendering.md) |
| Change the map editor, pause map, dev inspect, building textures or weapon wheel | [docs/architecture-ui-tools.md](docs/architecture-ui-tools.md) |
| Run a common change workflow | [docs/recipes.md](docs/recipes.md) |
| Test and verify a change before shipping | [docs/verification.md](docs/verification.md) |
| Debug surprising behavior or a known trap | [docs/gotchas.md](docs/gotchas.md) |
| Understand recent or historical changes | [docs/changelog.md](docs/changelog.md) |

When a document and the code disagree, **trust the code** and fix the document.

## Golden rules (the short version)

These are the invariants most likely to break the project. Each is expanded in the module
named beside it.

- **2D owns gameplay, 3D owns visuals.** Collision and game logic stay on `Node2D`; visible
  world geometry is built only by `city_3d.gd`. Never draw visible world geometry from the
  2D city node. ([core](docs/architecture-core.md))
- **Keep 2D footprints and 3D meshes in sync** when changing a building, prop or road shape.
  ([core](docs/architecture-core.md))
- **Rebuilds are signal-driven.** Layout edits end in `City._notify_changed()`; prop-only
  edits use `_notify_props_changed()` so they do not re-run the whole road build.
  ([core](docs/architecture-core.md))
- **Raised medians are visual only.** They have no 2D collision; the player, cars and bullets
  pass over them. ([roads](docs/architecture-roads.md))
- **Do not widen a road to add the shoulder.** `ROAD_SHOULDER_W` already grows the asphalt
  outward while the shader keeps the authored lane widths. ([roads](docs/architecture-roads.md))
- **Every urban road tip must end at a real junction**; only rural/farm/ramp/racetrack roles
  may fade into open ground. ([roads](docs/architecture-roads.md))
- **Load-time geometry queries use the shared index** (`City.get_road_frame()` and
  `build_segment_index()`), not per-junction or per-road scans. ([core](docs/architecture-core.md))
- **Bump `DEFAULT_MAP_VERSION` in `city.gd` when the shipped map changes**, or an old
  `user://` save will hide it. ([data](docs/data-persistence.md),
  [gotchas](docs/gotchas.md))
- **Performance lives in `quality.gd`.** Keep every new knob in `KNOBS` and in every
  `PRESET_VALUES` table, and document whether it is build-time or live.
  ([rendering](docs/architecture-rendering.md))
- **Keep `.uid` files; never hand-edit `.godot/` or imported binaries.** GDScript uses tabs,
  typed variables where practical, and matches the surrounding style.
  ([core](docs/architecture-core.md))

## Maintenance: keep these docs current

Treat this documentation as part of the code, not optional prose.

Update the index **and** the matching `docs/` module in the same change when you touch:

- entry scenes, main scene, node wiring or the startup/title flow;
- file/folder layout, new major scripts, removed systems or renamed tools;
- controls, HUD text or touch behavior;
- how to run, profile, test, build or export (including presets);
- map schema, save location/versioning, default map, generators or import workflow;
- coordinate conventions, asset/prop pipeline rules or architecture invariants;
- known limitations and gotchas.

When updating:

1. Verify statements against the code rather than trusting older prose.
2. Prefer editing the relevant table row or bullet over rewriting a whole module.
3. Keep `AGENTS.md` surface-level; put new detail in `docs/` and link it in the index.
4. Update the short **Last verified** line here and append the pass to
   [docs/changelog.md](docs/changelog.md).
5. Delete or rewrite obsolete sections — stale instructions are worse than none.

If you are unsure whether something is still accurate, inspect the source before relying on
it; when in doubt, point to the authoritative file or header comment instead of duplicating
details that drift.
