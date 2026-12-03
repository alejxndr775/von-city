# Fix B — coastal water clearance (roads 80/82 class)

Owner: R. Status: **FIXED, candidate re-proven** (seed 27).
Validator V re-gate still owns the ship call; A/C/D remain with their owners.

## Defect (from `swarm/build_V_validation.md` §3-B)

`audit_island` FAIL: 2 roads with shoreline clearance below asphalt
half-width (`width/2 + 60`, the audit rule):

| Road | Worst | Needed | Location |
|---|---|---|---|
| 80 | 201.7 px @ (-193714, 44806), 11 samples | 780 | west / port coast, mid-run |
| 82 | 111.1 px @ (-113723, -190677), 6 samples | 780 | north coast, mid-run |

Both are `coast_rural` arcs from `build_coastal_roads()` (width 1440,
half 780). Mid-run bows, not end-trims — the existing
`clip_runs_to_polygon` + end-trim (`half + 60 + 1400`) in `add_road()`
never saw them: the centerlines were on land (`clipped_roads: 0`).

## Root cause

`build_coastal_roads()` holds its line off the water with **radial**
`ray_hit(CENTER, …)` readings (`max(shore-10500, belt+6500)`, capped at
`shore-6500`, ±1400 sine). In a concave bay the radial clearance is not
the true clearance: the nearest water sits far off the CENTER ray, so a
chord between two 6500-clear soundings cuts the bay corner and dips to
~100–200 px true distance. Same hazard class existed (latent) in the A4
outer leg and the Seaview loop/beachfront.

## Fix (`generate_realistic_city.py` only)

True-shore helpers on `CityBuilder` (measured exactly like
`eyesore_audit/audit_island.py`):

- `shore_distance(p)` — nearest distance to the real baked ring edges
  (main ring, 332 edges; bbox-pruned, cheap).
- `push_landward(p, half, extra=1400)` — walk a shore-tight point toward
  `CENTER` (deep inland) until `dist >= half + extra`.
- `shore_safe_path(pts, half, extra)` — push interior samples, then up to
  4 adaptive rounds of midpoint-check-and-splice so a straight chord
  between two clear soundings cannot cut a bay. **Endpoints never move**
  (gateways / T-junctions / resort gateway stay attached); the coast
  stays discontinuous.
- `_shore_clear_pieces(run, half)` + `add_road()` net — every clipped run
  is proven against the audit rule (`half = full_width/2 + ROAD_SHOULDER`,
  parking bays included) with a midpoint bow-tie fast path and 700 px
  dense sampling only for near-shore runs; only clear stretches survive
  (split coasts stay discontinuous, fully wet runs count `rejected_shore`).

Call sites (push half covers a rolled parking bay, so bays never break
the guarantee):

- `build_coastal_roads()` — `COLLECTOR/2 + shoulder + PARKING_LANE_W`
  (1140); pushed path stored to `coast_paths` so settlements attach to
  the corrected centerline.
- `inner_leg_points()` — bend candidates must also clear
  `ARTERIAL/2 + shoulder + 1400`.
- `build_seaview_roads()` — A4 outer leg (`ARTERIAL/2 + shoulder`),
  resort loop legs and beachfront (collector / local + parking halves).
  Seaview clearance was already ~9.5 k, so these wraps are hardening
  no-ops; T-junctions verified linked after the fix (beachfront road 217
  links roads 75/215/216, all `coast_resort`).

## Re-prove (seed 27, `--road-signs`)

`python generate_realistic_city.py --out new_city.json --road-signs --seed 27`
→ 218 roads (+3: two bay-cut arcs gained midpoint-splice pieces),
1061 buildings / 578 floors / 3823 props;
`rejected_shore: 0` (the push fixed everything; the net never dropped a
run), `clipped_roads: 3` (real splits only), same 2 design midtown
orphans pruned.

| Check | Before | After |
|---|---|---|
| `audit_island` roads below half-width | 2 (202 / 111 px) | **0** (worst sample margin +104 px over half; 0 center samples outside; buildings/floors/props 0) |
| `audit_overlaps` | 0 | 0 |
| `audit_props_on_roads` | 10 (A/D defects) | 0 (with the in-tree A + D fixes composed) |
| `audit_props_in_buildings` | 0 | 0 |
| `mutcd --check-only` | 0 FAIL / 14 WARN | **0 FAIL / 14 WARN** (same rural M3/M5/M7 classes, no action) |
| `road_path_probe` | 1 comp, 24/24, worst 10 ms | **1 comp (873 nodes/1167 edges), 24/24, worst 9 ms**; plaza/block/coast/water waypoints ok |
| `profile_load` TOTAL | 17.833 s (215 roads) | **17.037 s** (218 roads; ribbons 9.5 s, flush 10.2 s, towers 205 ms, foliage 4.0 s, traffic 254 ms) |
| preview eyeball | coherent | `new_city_preview.png` regenerated, coherent |

No `large_city.json` swap, no version bump (already 15): B is closed on
the candidate; ship waits on V's full re-gate over all four owners.
