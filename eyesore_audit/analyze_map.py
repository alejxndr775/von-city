#!/usr/bin/env python
"""Read-only diagnostics for the eyesore audit (no map writes)."""
import collections
import json
import math
import sys

path = sys.argv[1] if len(sys.argv) > 1 else "large_city.json"
with open(path, encoding="utf-8") as f:
    data = json.load(f)
roads = data["roads"]
props = data["props"]
print("roads", len(roads), "props", len(props), "manual_crosswalks", len(data["crosswalks"]))
print("prop counts", dict(collections.Counter(p["id"] for p in props)))

signs = [p for p in props if p["id"] in {
    "onewaysign", "donotenter", "keepright", "yieldsign", "stopsign"}]
close = []
for i, a in enumerate(signs):
    for b in signs[i + 1:]:
        dist = math.dist(a["pos"], b["pos"])
        if dist < 350.0 and a["id"] != b["id"]:
            close.append((round(dist, 1), a["id"], b["id"], a["pos"], b["pos"]))
print("close unlike sign pairs", len(close))
for row in sorted(close)[:50]:
    print(row)

oneway_segments = []
for i, road in enumerate(roads):
    if road.get("oneway"):
        oneway_segments.append(i)
print("one-way segments", len(oneway_segments), oneway_segments)

# Co-located same-type signs indicate arc-seam duplication.
for pid in ("onewaysign", "donotenter", "keepright"):
    items = [p for p in props if p["id"] == pid]
    near = 0
    for i, a in enumerate(items):
        if any(math.dist(a["pos"], b["pos"]) < 500.0 for b in items[i + 1:]):
            near += 1
    print(pid, "count", len(items), "with same-type neighbour <500px", near)

print("manual crosswalks", data["crosswalks"])
