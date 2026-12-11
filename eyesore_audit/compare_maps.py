#!/usr/bin/env python
"""Compare an eyesore-repair candidate with the preserved shipped baseline."""
import collections
import json
import math
import sys

before_path = sys.argv[1] if len(sys.argv) > 1 else "eyesore_audit/before/large_city.json"
after_path = sys.argv[2] if len(sys.argv) > 2 else "large_city.json"
with open(before_path, encoding="utf-8") as f:
    before = json.load(f)
with open(after_path, encoding="utf-8") as f:
    after = json.load(f)

def equivalent(a, b, tolerance=0.0001):
    if isinstance(a, (int, float)) and isinstance(b, (int, float)):
        return math.isclose(a, b, rel_tol=0.0, abs_tol=tolerance)
    if isinstance(a, list) and isinstance(b, list):
        return len(a) == len(b) and all(equivalent(x, y, tolerance)
                                       for x, y in zip(a, b))
    if isinstance(a, dict) and isinstance(b, dict):
        return set(a) == set(b) and all(equivalent(a[k], b[k], tolerance)
                                       for k in a)
    return a == b


print("counts before/after")
for key in ("roads", "buildings", "floors", "props", "crosswalks"):
    print(" ", key, len(before.get(key, [])), "->", len(after.get(key, [])))
print("prop types before/after")
bcounts = collections.Counter(p["id"] for p in before["props"])
acounts = collections.Counter(p["id"] for p in after["props"])
for pid in sorted(set(bcounts) | set(acounts)):
    if bcounts[pid] != acounts[pid]:
        print(" ", pid, bcounts[pid], "->", acounts[pid])

allowed_roads = {165, 167, 168, 169}
broads = before["roads"]
aroads = after["roads"]
if len(broads) == len(aroads):
    changed = [i for i, (a, b) in enumerate(zip(broads, aroads))
               if not equivalent(a, b)]
    unexpected = [i for i in changed if i not in allowed_roads]
    print("changed roads", changed)
    print("unexpected road diffs", unexpected)
else:
    print("road count changed; inspect index mapping manually")

# The terminal may move as part of the road/forecourt repair; every other
# building should remain byte-for-byte equal when counts are unchanged.
if len(before["buildings"]) == len(after["buildings"]):
    changed_b = [i for i, (a, b) in enumerate(zip(
        before["buildings"], after["buildings"])) if not equivalent(a, b)]
    print("changed buildings", changed_b)
    print("unexpected building diffs", [i for i in changed_b if i != 490])

print("manual crosswalks after", after.get("crosswalks", []))
print("map_version", before.get("_meta", {}).get("map_version"), "->",
      after.get("_meta", {}).get("map_version"))
