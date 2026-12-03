# Fix D — resort lamp row on road 214 carriageway

Owner: R (roads). Filed by V in `swarm/build_V_validation.md` §3-D
(seed-27 v4 candidate: props 149–154, `streetlight` @ y=124500,
x 86k–104k, depths 61–900 on road 214 = beachfront w1680).

## Root cause

`CityBuilder.build_pois()` (P18 SEAVIEW RESORT) hand-placed 6 lamps
exactly on the beachfront centerline:

```python
for k in range(6):
    self.add_streetlight((86000.0 + k * 3600.0, 124500.0),
                         yaw=90.0 if k % 2 else 270.0)
```

The yaw alternation was correct for an east–west street, but the
lateral curb offset was never applied — the lamps sat on the
carriageway instead of beside it. Meanwhile `furnish_roads()` already
lights the same street correctly under the coast_resort
sidewalk⇔streetlight rule (3.3k pitch, pole `half + ROAD_SHOULDER +
90` off centerline, arm yawed over the asphalt, alternating sides),
so the manual row was both wrong *and* a duplicate.

## Fix (`generate_realistic_city.py`, P18)

- Deleted the manual centerline lamp loop. `furnish_roads()` (runs
  after `build_pois()` in `build()`) is now the single owner of
  resort/beachfront lamps — same geometry the shipped map and
  `city_3d.gd _street_add_lamp` (pole 90 px inside the curb, arm over
  asphalt) expect. No `city_3d.gd` change needed; the renderer side
  was already correct.
- Hardened the resort palm row kept in the same block: a candidate
  palm inside any already-placed floor slab polygon is now skipped.
  (Measured clearance was already ≥400 px south of the boardwalk
  slabs, but `add_palm(check=True)` never tested floors, so the
  invariant is now enforced rather than accidental.)

## Verification (seed 27, `--road-signs`)

- Regen: 215 roads / 1061 buildings / 578 floors / 3778 props
  (−6 = the deleted centerline row; all other counts identical).
- `audit_props_on_roads`: **0 streetlight hits** (was 6).
  Remaining 4 hits are all `donotenter` on road 208 — defect A,
  owner P, untouched by this fix.
- Beachfront lamps now sit at ±~990 px off centerline (half 840 +
  shoulder + 90), alternating sides; resort palm row all clear of
  slabs.

## Re-gate note for V

Re-run full gate on `--seed 27` after A/B/C land; expect props-on-roads
0 once A is fixed. No version bump (MAP_VERSION / DEFAULT_MAP_VERSION
already 15), no `large_city.json` swap from this fix alone.
