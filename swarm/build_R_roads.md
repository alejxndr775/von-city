# Builder R/5 — v4 roads (work log)

Scope: road builders in `generate_realistic_city.py` only. POI boxes, building/
floor/prop placement and all validation belong to Builders D/P/V. Conforms to
`swarm/01_roads.md` (width law), `swarm/04_integration.md` rulings 1–7,
`swarm/brainstorm_A_infra.md` §4 (access contracts) and
`swarm/brainstorm_B_coast.md` §3 (Seaview asks).

## Status: committed (partial — full-gen validation TODO)

`build_v4_access_roads()` + `build_seaview_roads()` are in the generator and
hooked into `build()` after `build_landmark_access_roads()`. Roads-only smoke
(seed 27: all builders to date): **17 new roads, 1 connected component, all
new roads in main** (checked by fingerprint, pre/post `prune_orphan_streets`).

TODO (Validator V): full gen + `audit_island` 0/0/0 + overlap/prop audits 0 +
`mutcd --check-only` 0 + `road_path_probe` 1-component 24/24 + `profile_load` /
`traffic_probe` + preview eyeball. Seed-27 baseline already carries 2 tiny
detached midtown grid fragments that `prune_orphan_streets` drops by design.

## What changed in `generate_realistic_city.py`

- **E1/E2 estate spines deleted.** `add_subdivision()` removed (zero callers;
  both `add_subdivision` calls were already gone). Corridors reused, not
  asphalt: drive-in entry collector follows the E1 corridor to the field
  gate; outlet loop sits on the E2 site.
- **D4 North grid deleted** (already gone on arrival; kept deleted). Only
  remnant: one prison spur (below). East (`east_residential`, shrunk
  30k×38k) is the single residential district.
- **University roads:** none existed (no university district in the file) —
  nothing to delete. The box holds the fairground.
- **Width law** HIGHWAY 2880 / ARTERIAL 2400 / COLLECTOR 1440 / LOCAL 960 /
  RAMP 640: all new roads snap to it; both A4 legs pass `parking=0.0`
  (arterials never take bays, ruling 6).

## New roads (`build_v4_access_roads` / `build_seaview_roads`)

| # | Road | Width / role | Sidewalk / parking | Attach |
|---|---|---|---|---|
| R1 | Fairground N collector `[(8000,31000)→(62000,31000)]` | 1440 midtown | both/390, bays 0 | crosses downtown/east grids |
| R2 | Fairground E collector `[(55000,25000)→(55000,63000)]` | 1440 midtown | both/390, bays 360 | crosses east grid; meets R1 |
| R3 | Drive-in entry collector (E1 reuse → gate `(83500,-65000)`) | 1440 midtown | both/390, bays 360 | starts at nearest street (~15k leaf) |
| R4 | Outlet loop, 4 open sides ±(12k,8k) of `(105000,78000)` | 1440 midtown | both/390, bays 360 | via R7 connector |
| R5 | Outlet lot entries S/N `[(101000,70000→73500)]`, `[(109000,86000→82500)]` | 960 midtown | both/390, bays 0 | touch loop + lot edge |
| R6 | Prison spur (gate `(18000,-82000)` mid-spur, →`(18000,-94500)`) | 960 **rural** | none, bays 0 (unlit; MUTCD-restored category) | starts at nearest street (~24k spur) |
| R7 | Outlet connector (loop W corner → nearest street ~19k) | 1440 midtown | both/390, bays 360 | anchor resolved **before** loop exists |
| R8 | Precinct lot stub (toward `(34000,34000)`, ≤6k) | 960 midtown | both/390, bays 360 | leaf; skipped if a street is already <1200 px away |
| R9 | A4 inner leg (stadium ring S point → nearest seaward gateway inner) | 2400 arterial, median | both/390, bays 0 | shared endpoints both ends |
| R10 | A4 outer leg (gateway outer → `(95000,111000)`) | 2400 arterial, median | both/390, bays 0 | starts at gateway outer |
| R11 | Resort loop legs x=91500 / x=98500, gateway → y=124500 | 1440 coast_resort | both/390, bays 360 | T-junction pair onto beachfront |
| R12 | Beachfront `(84000,124500)→(95000,124500)→(106000,124300)` | 960 coast_resort | both/390, bays 360 | bounded stub; discontinuous (ruling 7) |

Market hall: **no new road** (existing high-street frontage, per C3). No new
through-roads anywhere; market/precinct use existing streets + R8.

## Seaview notes (B §3)

- A4 terminus is the resort gateway **(95000,111000)**. The gateway used is
  resolved at runtime (`seaward_gateway`: nearest outer; seed 27 → gateway 1
  outer `(98162,115816)`). The B-sketch via-point `(60000,95000)` sits
  **inside** the beltway, so it was dropped: the outer leg runs gateway-outer
  → resort direct, each sample pushed outside the ring (`chord_outside_ring`,
  4k margin + on-island revert guard, so the push can never trade a
  highway-junction risk for a water violation).
- Inner leg bends around classic reserves + stays 3k off the beltway
  (`inner_leg_points`, 8 bends, falls back to straight chord).
- Beachfront y≈124500, x 84–106k stays ≥4.5k landward of B's measured
  waterline (134k @x80–95k → ~130k @x105k); no centerline can pass south of
  waterline − half-width − 60 − 1400 (`add_road` trims clipped ends
  automatically). East end stops at x=106k where the shore falls to ~123k.
- Resort box (`RESORT_C/HX/HY`, Builder D) is a grid-only exclusion
  (`in_poi_box`); `add_road` stays permissive so R10–R12 build through it.

## Gotchas hit while wiring (for the next builder)

- **Closed rings build nothing.** A duplicate-first-point loop trips
  `add_road`'s degenerate-run skip (`dist(run[0],run[-1]) < 1.0`). The
  outlet loop is four open sides with shared corners.
- **Anchor-before-build.** `nearest_street_point` sees roads built so far —
  resolving the R7 anchor after the loop snapped it to the loop itself
  (degenerate V, whole cluster pruned). Resolve anchors to the pre-existing
  graph first.
- **Ring push-out vs shore.** A 12k beltway margin shoved the A4 outer leg
  into a bay (878 px stub after island clip). Margin is now 4k (past the
  combined asphalt shoulders) with an on-island revert.
- Dead-end stubs (beachfront ends, R8) are leaves, not U-turn nodes — legal
  per 01 §3.
- `MAP_VERSION` is already 15 (another builder bumped it); `city.gd`
  `DEFAULT_MAP_VERSION` bump + `AGENTS.md` row stay with the integrator.
