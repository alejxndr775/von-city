# Fix A — prison DNE wall → 2 gate signs (Builder P, DONE pending re-gate)

Gate failure A from `swarm/build_V_validation.md` §3 (seed-27 v4 candidate):
~70 `donotenter` panels ringing the prison compound (x 7000–24500 /
y -90000–-74000, props 0–104) + 4 of them inside road 208 asphalt.
Per 04 §1/§3 + build_X row 5 the facility gets 2 gate signs, never a DNE wall.

## Change (`generate_realistic_city.py`, P14 block only)

- Deleted the `donotenter` wall ring (`wx/wy` loop, ~70–100 panels) and the
  two old south-wall `stopsign`s at `(px ± 900, y1)`.
- New: one `stopsign` + one `keepright` flanking the prison spur at **mid-spur**
  (`gate_p == PRISON_C` in `build_v4_access_roads`), never at the detach point.
  History: the first version stepped out in ±x, but the spur meets the gate
  diagonally (detach leg runs in from the SW, road 208 seg 1), so the west sign
  landed at clearance -36. It was committed inside 3781223 (defect-D commit,
  message silent on P14). This fix corrects the offset to the local normal of
  the entry leg with a nudge-out loop (950 → 1200 → 1500 → 2000 px) that keeps
  the first candidate with `road_clear >= 260` (spur half-width is 540, so 950
  lands at ~410 clear on a straight approach).
- Untouched: all P14 buildings (cell block, wings, admin, yard slab, 2 guard
  towers), the floor, and the recorded POI door `(px, y1 - 1500)` — Agent 1's
  keep-junctions->=1300-px contract is unchanged. No schema/`MAP_VERSION` change.

## Coordination notes

- Same file already holds an uncommitted boardwalk fix (failure C hunk, in tree
  before this edit — different region, no overlap). Whoever commits second:
  keep both hunks; this fix was verified together with that hunk in the tree.
- `swarm/build_P_pois.md` P14 row updated to the gate-sign-only design.

## Verification (seed 27, `--road-signs`, regen in-tree 2026-12-02)

- `audit_props_on_roads.py` → **0** (was 10; the 4 road-208 DNE are gone).
- DNE in x 7000–24500 / y -90000–-74000 → **0**; DNE within 12k of
  `(18000, -82000)` → **0** (wall rectangle gone).
- Gate signs: `stopsign` (18504, -81194) clear **410** + `keepright`
  (16940, -83696) clear **520** — both ≥ 260, both ~1.3k of mid-spur gate
  (normal-offset: the detach leg enters the gate diagonally from the SW).
- P14 door still `(18000, -75500)`, 19000 px from the nearest road endpoint
  (≥ 1300 contract holds).
- `audit_island.py` → roads 80/82 only (failure B, not this fix); buildings /
  floors / props outside: 0. `mutcd_audit_fix --check-only` → **0 FAIL**,
  14 WARN (same classes as the V baseline: M3 rural roles incl. spur 208).
- Gen totals: 215 roads / 1061 buildings / 578 floors / 3673 props
  (candidate was 3784; delta = removed wall ring + old stops, + 2 gate signs).
