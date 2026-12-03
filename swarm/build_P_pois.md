# Builder P/5 — Von City v4 POIs (footprints + _meta)

Status: IMPLEMENTED in working tree (`generate_realistic_city.py`), untested —
no full gen ran. Validator V: build signals pending; run gen + audits per §5.

## What P owns (vs peers)

- Builder D (done): v4 boxes (`FAIR/PRISON/DRIVEIN/OUTLETS/MARKET/PRECINCT`,
  `RESORT/LIGHTHOUSE/SOUTHAVEN`, `D4W_BUFFER`), `in_poi_box()` grid gating,
  D4/D6/university deletion, MAP_VERSION 15, 12 landmark keys.
- Agent 1 (roads): POI **access leaves** still pending (no POI access roads in
  `build_landmark_access_roads()` yet). P emits **door coords** in
  `_meta.pois`; Agent 1 must keep junctions ≥ 1300 px from them.
- Agent 3/others: HOSPITAL/TECH/LOGISTICS/GOLF box interiors (not P scope).

## Code added (`generate_realistic_city.py` only, schema v8 unchanged)

- `CityBuilder.pois` / `poi_bus_stops` state (`__init__`).
- `build_pois()` — hooked in `build()` right after `build_retail()` (overlap
  grid complete, road index ready, landscapes not yet planted).
  All heroes use `force=True` (boxes already exclude district grids) so
  placement is deterministic; **`road_clear >= 260` + island tests still apply**
  (they live outside the `force` bypass in `add_building`).
- `poi_record()` → `_meta.pois` entries P12–P18 `{id, kind, pos, size, door}`.
- `poi_bus()` → T1-pattern kit (3000×1200 bay slab + 2 shelters 600×400 h120)
  snapped via `nearest_street_point()` over streeted roles; records
  `{id, pos, road_idx}` (`road_idx: -1` = name hook for Agent 4; roads are
  unnamed). If no streeted road exists yet (access leaves pending), the stop is
  skipped with a `rejected_road` stat — re-run after Agent 1.
- `add_floor_shore()` — direct-append for sand slabs (boardwalk/marina/pier)
  where `poly_on_island` fails; 30k bounds cap, `shore_slabs` stat.
- `_meta`: `transit = {bus_stations: [B1..B4],
  lightrail: {status: reserved, stops: [L1..L4],
  corridor: downtown ring → midtown → suburb E → airport perimeter}}`,
  plus `pois: self.pois`. Landmarks untouched (12 keys, §4).

## Footprints (all authored heights ≤ 900 < 1100 cap)

| POI | Contents |
|---|---|
| P12 VON FAIR @ (35000,45000) | grounds slab 24×18k r320; market hall 3600×2200 h200; 2 sheds 2800×1600 h150; big-top octagon (`ell_pts` n=8, ~6k dia) h320; ticket booth 1200² h150; 15 kiosks 500–800² h100–140 (3×5, seeded rng) |
| P14 prison @ (18000,-82000) | cell block 3000×1400 h320; 2 wings 2000×1200 h220; admin 1500×1000 h180; yard slab 8×6k; gate = 1 `stopsign` + 1 `keepright` flanking the prison spur at mid-spur (`gate_p == PRISON_C`, stepped out along the entry-leg normal until `road_clear >= 260`); 2 guard towers 600² h500 |
| P13 STARLITE @ (100000,-65000) | screen 2400×600 h420; hut 800×600 h120; field slab 20×14k r60; 2 concessions 1200×900 h130; 4×9 speaker-post rows (short `st-1`×4 `avenuelamp` stacks — **static**, see §3) |
| P15 OUTLETS @ (105000,78000) | 3 bars 4000/3600/3000×1800 h170/190/210, 150 px alley gaps, palettes mid/down/ind; lot slab 16×9k |
| P16 market @ (-6000,14000) | hall 5200×3200 h240; apron 6000×2000 r320; 8 stalls 600² h100 (2×4) |
| P17 precinct @ (34000,34000) | police 3200×2200 h260; fire 2800×2000 h220; hose tower 800² h500; muster yard 4×3k; impound slab 12×8k (Agent-1 lot street supplies bays) |
| P18 SEAVIEW @ (95000,118250) | H1–H3 2600×2200 h500/650/800 @ (90000,127000)/(97000,127000)/(104000,125500); bar row 3×900×1800 h180 @ y123500; aquarium 4200×3000 h220 + plaza 5000×1500 r320; ferry terminal 2000×1400 h200 @ (88000,124500); lighthouse 1200² h900 + lookout ring r1500 @ (78000,126500); lots 2×6000×4000; B4 @ (95000,114500); boardwalk 3×12k×1.6k, marina 8×5k, pier 1200×4000 (shore slabs); 12 palms + 6 streetlights explicit (landscapes skip POI boxes) |

Large slabs (24×18k etc.) are safe: the generator stores `points`, and
`city.gd from_dict` only clamps rect slabs — custom outlines bypass
`FLOOR_MAX_SIZE`. Verified by code read, not by gen.

## Known deviations / risks (§3)

1. **Speaker posts are static.** Knock rule covers streetlight/utilitypole/panel
   signs; `avenuelamp` short stacks were chosen to avoid wire-stringing
   (`_build_utility_wires` pairs standing `utilitypole`s) and night-pool
   membership. If V wants knockable posts, use `up-1`-only `utilitypole` stacks
   and confirm no wires attach.
2. **Doors ≥1300 from junctions is a contract, not a check.** Doors sit deep in
   each box (≥4k from box edges except the gate side); Agent 1 must verify
   against built junctions. Door coords are in `_meta.pois`.
3. **Bus stops may self-skip** (`rejected_road`) until access leaves exist —
   re-run gen after Agent 1 and confirm 4 `bus_stations`.
4. **Prison has no `donotenter` wall** (gate failure A: the panel ring drew a
   DNE rectangle and fouled road 208 asphalt). The gate is 1 `stopsign` + 1
   `keepright` at mid-spur only — cidos visual sign-off on the tour.
5. **Lighthouse beacon** is a city_3d/visual call (sl-3 lens reuse); not in P scope.

## §5 Validation (for V / Agent 4)

1. `python generate_realistic_city.py --out /tmp/vc_p.json --road-signs`
2. `audit_island.py` → 0/0/0 (esp. H3, lighthouse, pier slabs); overlap/prop
   audits 0; `mutcd_audit_fix.py --check-only` → 0 map-fixable.
3. `road_path_probe.gd` → 1 component, 24/24.
4. Confirm in JSON: 12 landmarks, `transit` (4 bus + LRT reserved), 7 `pois`
   with doors; kiosk count 15; wall ring ~150 props.
5. Preview eyeball: fair midway car-free, drive-in field traffic-free, prison
   wall closed except gate, boardwalk = 3-slab shoreline ribbon, no asphalt on
   sand/water.
