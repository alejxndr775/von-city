# Builder V — FULL ship-gate validation, v4 candidate seed 27

Verdict: **CONDITIONAL FAIL** — 4 generator bugs filed back (A–D below).
No `large_city.json` replacement. `city.gd DEFAULT_MAP_VERSION` bumped
14→15 in this change (old user saves retire to `.pre_v15.bak`, observed
working in the probe runs); generator already at `MAP_VERSION = 15`;
schema stays `version: 8`.

Outputs (candidate only): `new_city.json` (2,391,173 B) + `new_city_preview.png`.

## 1. Command log

```
# v4 builders landed: 307aebd (R access roads), bf982c6 (P POIs), build_X/D/P/R present
city.gd: DEFAULT_MAP_VERSION 14 → 15   (uncommitted, committed with this doc)
python generate_realistic_city.py --out new_city.json --road-signs --seed 27
  → swarm/gen_v4_seed27.log
python preview_large_city.py --src new_city.json --out new_city_preview.png
  → "wrote new_city_preview.png (2000x2000): 215 roads, 1061 buildings, 578 floors, 3784 props"
python eyesore_audit/audit_island.py new_city.json
python eyesore_audit/audit_overlaps.py new_city.json
python eyesore_audit/audit_props_on_roads.py new_city.json
python eyesore_audit/audit_props_in_buildings.py new_city.json
python mutcd_audit_fix.py --in new_city.json --check-only   (> swarm/mutcd_v4_seed27.log)
Godot headless road_path_probe -- res://new_city.json       (> swarm/godot_v4_seed27.log, part 1)
Godot headless profile_load -- res://new_city.json          (> swarm/godot_v4_seed27.log, part 2)
Godot headless traffic_probe  (candidate installed as user save, auto-restored)
  → swarm/traffic_candidate.log  (probe takes no path arg; user save restored, verified)
```

Seed-27 note confirmed: `pruned 2 orphans`, `street graph: 215 roads,
3 components, pruned 2 orphans` — two tiny detached 1-road grid fragments
removed by design. Graph below is 1 component.

Generation summary: 215 roads, 1061 buildings, 578 floors, 3784 props
(`rejected_road: 184, rejected_overlap: 305, rejected_island: 3,
rejected_reserve: 1, clipped_roads: 0, rejected_floors: 30,
rejected_road_reserve: 6, pruned_orphan_roads: 2, shore_slabs: 5`);
271 stop/yield panels added; `map_version: 15`; 12 landmark keys
(CIVIC SQUARE … SEAVIEW RESORT + VON FAIR, STARLITE DRIVE-IN).

## 2. Results

| Check | Result |
|---|---|
| island audit | **FAIL**: roads with clearance < half-width: 2 — road 80 (11 samples, worst 201.7 px @ (-193714, 44806), hw 780), road 82 (6 samples, worst 111.1 px @ (-113723, -190677), hw 780); floors outside: 2 — #574 (101000, 131300), #575 (109333, 125700). Center/props/buildings 0. |
| overlaps | **PASS**: building≠asphalt >50 px: 0 |
| props on roads | **FAIL**: 10 — 6× streetlight on road 214 centerline (props 149–154 @ y=124500, depths 61–900; road 214 = beachfront w1680) + 4× donotenter in road 208 asphalt ((7000,-75300) d391, (18200,-90000) d340, (7000,-74600) d95, (17500,-90000) d40) |
| props in buildings | **PASS**: 0 |
| MUTCD check-only | **PASS w/ notes**: 0 FAIL / 14 WARN (12×M3 roads 171–181+208, M5 11/278, M7 speed25×2/speed35×1; E1–E4 engine-only). Shipped baseline: 0 FAIL / 12 WARN (10×M3, M5 8/328, M7 speed25×5) — same WARN classes, rural role-None convention matches shipped (43 such roads). |
| road graph | **PASS**: 1 comp (858 nodes/1141 edges), 24/24 routes, worst 10 ms; plaza/block/coast/water waypoints ok |
| profile_load | recorded: TOTAL **17.833 s** (frame 243 ms; ribbons 9.9 s; parked 2403; floors 323 ms; flush 10.6 s; towers 205 ms; foliage 4.2 s; props 4.5 s; traffic_rebuild 333 ms). Reference: ~29 s for 231-road island — scales sensibly. |
| traffic (candidate) | **PASS**: 200 samples, oneway_bad=0 wrong_side=0 derails=0 head_on_close=0; PEDS routes=134 spots=19488 zebras=664 |
| preview eyeball | coherent (beltway, downtown, port, airport, circuit, fair, drive-in, resort, villages, farms); anomaly = defect A (below), visible as the red DNE rectangle N of downtown |

## 3. File-back (blocks ship, all generator-side — no hand edits made)

- **A (owner: P, X consulted): 70-sign DNE rectangle.** Props 0–104 ring the
  prison compound x 7000–24500 / y -90000–-74000 (+x=7000 column) with
  `donotenter` every ~700 px. Per 04 §1/§3 + X row 5 the facility gets 2
  gate signs (stopsign+keepright), never a DNE wall. 4 of them also sit in
  road 208 asphalt (see props-on-roads). Fix the facility-signing routine,
  regenerate.
- **B (owner: R): roads 80/82 water clearance.** Mid-run coastal (port west
  / north coast), not end-trims: 202 px and 111 px vs 780 px needed.
  Re-route landward or clip ends + re-prove.
- **C (owner: B/P): boardwalk slabs in water.** Floor 574 (C: y ≤131300)
  SE corner + floor 575 (E: east end from x≈109k) dip past the baked
  waterline (falls ~130k→123k across x 105–112k). Shift/shrink east ends
  landward (≥2 k inside per B §2), regenerate.
- **D (owner: R/B): lamp row on carriageway.** Props 149–154 (streetlights
  @ y=124500, x 86k–104k) sit exactly on road 214's centerline (depths up
  to 900 = hw). Yaw already alternates 90/270 — the lateral curb offset
  (±930) was never applied; a correct offset row (props 2337+) already
  exists. Delete or offset the centerline row in the placement routine.

M3 WARNs (roads 171–181, 208: role None + sidewalk none = shipped rural
convention) and M5/M7 residue need no action — at shipped parity.
`fps_bench`/`lowend_bench` (windowed, need GPU) not run; run post-fix on
the green candidate alongside the in-game tour (crosswalk yield, parking,
night pools, pause route).

## 4. Re-gate after fix

Regenerate `--seed 27`, expect: island 0/0/0, props-on-roads 0, MUTCD
0 FAIL (WARNs ≤ shipped classes), graph 1 comp 24/24, then swap
`large_city.json`, bump nothing (versions already 15), refresh preview +
tour/bench spots if landmarks moved, update AGENTS.md `large_city.json`
row + verification §3/§7.

## 5. Re-gate (round 2, fixes A–D landed as 2ab76c2 / 6bb136b / 3781223 / 3499915)

Verdict: **PASS** — all green, candidate accepted. `large_city.json`
still NOT swapped (awaiting ship instruction).

Regen (`swarm/gen_v4_seed27_r2.log`): 218 roads (B's fix nets +3:
`clipped_roads: 3`), 1061 buildings, 578 floors, 3823 props
(`rejected_shore: 0`), 275 stop/yield panels, same 12 landmarks.

| Check | Result |
|---|---|
| island audit | **PASS**: 0 center outside; 0 clearance < half-width; 0 bldg/floor outside; 0 props outside |
| overlaps | **PASS**: 0 |
| props on roads | **PASS**: 0 (DNE wall gone — `donotenter` total 0; no lamps at y=124500) |
| props in buildings | **PASS**: 0 |
| MUTCD check-only | **PASS**: 0 FAIL / 14 WARN (12×M3 rural, M5 9/281, M7 speed25×2/speed35×1; E1–E4 engine-only) — same classes as shipped baseline |
| road graph | **PASS**: 1 comp (873 nodes/1167 edges, 218 roads), 24/24 routes, worst 8 ms; plaza/block/coast/water ok |
| profile_load | recorded: TOTAL **14.822 s** (frame 239 ms; ribbons 9.0 s; parked 2348; flush 9.5 s; foliage 2.7 s; props 2.9 s; traffic_rebuild 174 ms) |
| traffic (candidate) | **PASS**: 200 samples, oneway_bad=0 wrong_side=0 derails=0 head_on_close=0 (PEDS routes=137, route_links=157) |
| preview eyeball | **PASS**: coherent; DNE rectangle gone (prison compound reads as grey slabs, no red ring); no asphalt in water, no towers on roads |

Fix verification: A — prison ring bbox holds 0 DNE (2 gate signs per 2ab76c2);
B — island 0/0/0; C — slabs landward; D — centerline lamp row absent.
M3 WARN roads renumbered (174–184 + 211) by the +3 road shift; same rural class.

Ship path (per 04 §6, needs ship go-ahead): swap `large_city.json`,
refresh preview, update `tour.gd` / `road_tour.gd` / `fps_bench.gd` /
`lowend_bench.gd` / `_perf_probe.gd` spots if landmarks moved, update
AGENTS.md `large_city.json` row (218/1061/578/3823, v15) + verification
§3/§7 numbers, run `road_path_probe` post-swap, then in-game tour +
`fps_bench` noon/night + `lowend_bench`.
