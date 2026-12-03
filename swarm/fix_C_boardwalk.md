# Fix C — boardwalk slabs in water (generate_realistic_city.py)

Owner: B/P. Validation: `swarm/build_V_validation.md` §3 item C.

## Bug

Seed-27 v4 candidate: `audit_island` reported 2 floors outside —
#574 (101000, 131300, boardwalk C SE corner) and #575 (109333, 125700,
boardwalk E east end). The baked waterline falls ~130k → ~123k across
x105–112k (Agent B §2 readings: x100k → ~132k, x105k → ~129.8k,
x110–115k → ~122.9k), so C's east end (x→101k) and E's run (x100–112k,
south edge y127300) dipped past the bake.

## Fix

Boardwalk slabs stepped down with the shoreline; every water-side
(south) edge now ≥2k inside the waterline (marina basin + pier already
were, unchanged):

| Slab | Before (center, size) | After | South edge vs local waterline |
|---|---|---|---|
| W | (83000,131000) 12k×1.6k | unchanged | 131800 vs ~134–135k → ≥2.2k ✓ |
| C | (95000,130500) 12k×1.6k (x89–101k) | (92000,130000) 10k×1.6k (x87–97k) | 130800 vs ~133–134k → ≥2.4k ✓ |
| E | (106000,126500) 12k×1.6k (x100–112k) | (101000,126500) 8k×1.6k (x97–105k) | 127300 vs ~129.8–133k → ≥2.5k ✓ |

E stops at x105k, clear of the 109k+ plunge; its north edge (125700)
keeps the 300 px gap to beachfront road 214's south asphalt edge
(125400), same as before. Slabs stay contiguous W→C→E at x89k / x97k.

## Proof

`py -3 generate_realistic_city.py --out new_city_fixC.json --road-signs --seed 27`
→ 215 roads / 1061 buildings / 578 floors / 3784 props (same as gate
candidate), then `audit_island`:

- floors outside: **0** (was 2) ✓
- roads 80/82 clearance still flagged — that is failure **B** (owner R), untouched
- temp candidate `new_city_fixC.json` deleted after the audit; no map shipped
