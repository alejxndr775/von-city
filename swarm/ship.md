# Ship: Von City v4 map (seed 27, round 2) — 2026-12-03

Validation **PASS** (`swarm/build_V_validation.md` §5, commit `fb2a07b`).
Candidate accepted, swapped as the shipped default.

## What shipped

- `large_city.json` := round-2 `new_city.json` (byte-identical, `fc /b` clean):
  218 roads / 1061 buildings / 578 floors / 3823 props,
  schema `version: 8`, `_meta.map_version: 15`, `--seed 27`.
- `large_city_preview.png` regenerated via
  `preview_large_city.py --src large_city.json --out large_city_preview.png`
  ("wrote large_city_preview.png (2000x2000): 218 roads, 1061 buildings,
  578 floors, 3823 props").
- Old v14 files (`large_city.json` 231-road + old preview) backed up to
  `C:\Users\erdas\AppData\Local\Temp\opencode\voncity_v14_backup\`
  (NOT in git — the v14 shipped map was never tracked). Round-2 staging files
  `new_city.json` / `new_city_preview.png` removed after the byte-compare.
- New POIs in the shipped map: VON FAIR (35000, 45000),
  STARLITE DRIVE-IN (100000, -65000), SEAVIEW RESORT (95000, 118250),
  prison (18000, -82000), outlets (105000, 78000).
- 36 roads carry a 360 px curb parking bay per side; prop mix includes
  276 stopsign + 12 keepright (275 stop/yield panels), 2009 streetlights,
  1187 palms, 82 utility poles.

## Spot updates (landmark moves)

- `tour.gd`: `coast_south` → (22483, 164634), `coast_north` → (95012, -183647);
  added `von_fair`, `starlite_drivein`, `seaview_resort`, `prison`, `outlets`.
- `road_tour.gd`: `southhaven`/`northwick` → same new coords; added the same
  five POI stops. (`estate_northeast` already sits on the STARLITE site.)
- `fps_bench.gd`: `coast_south`/`coast_north` → same new coords (9 stops kept).
- `lowend_bench.gd`: no change (spawn/downtown/park/port/airport unmoved).
- `_perf_probe.gd`: no change (default `metropolitan_park` unmoved).

## Post-swap probes (2026-12-03, this tree)

- `road_path_probe -- res://large_city.json`: **1 comp (873 nodes/1167 edges,
  218 roads), 24/24 routes, worst 9 ms**; plaza/block/coast/water waypoints ok.
- `profile_load -- res://large_city.json`: **TOTAL 16.908 s** (frame ~239 ms,
  ribbons 9.4 s, batch_flush 10.1 s, foliage 3.9 s, props 4.2 s, towers 184 ms,
  floors 324 ms, traffic_rebuild 260 ms); road_frame 218 polylines /
  340 junctions / 672 zebras / 80 median runs; parked 2348.
- `AGENTS.md`: `large_city.json` row (v15, 218/1061/578/3823 + POI coords),
  versioning bullet (v15 shipped), verification §3 (§17 s / 340 / 672 / 2348,
  graph 873/1167), untracked-tree gotcha, Last verified line.

## Manual (needs GPU — NOT run here)

- In-game tour (crosswalk yield, parking, night pools, pause route).
- `fps_bench.tscn` noon + `-- --night`; `lowend_bench.tscn`.
