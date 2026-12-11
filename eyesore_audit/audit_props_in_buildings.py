#!/usr/bin/env python
"""List roadside prop centers inside building footprints (read-only)."""
import collections
import json
import sys

path = sys.argv[1] if len(sys.argv) > 1 else "large_city.json"
with open(path, encoding="utf-8") as f:
    data = json.load(f)


def footprint(b):
    if b.get("points"):
        return b["points"]
    x, y = b["pos"]
    w, h = b["size"]
    return [[x - w / 2, y - h / 2], [x + w / 2, y - h / 2],
            [x + w / 2, y + h / 2], [x - w / 2, y + h / 2]]


def inside(p, poly):
    result = False
    j = len(poly) - 1
    for i, a in enumerate(poly):
        b = poly[j]
        if ((a[1] > p[1]) != (b[1] > p[1])) and p[0] < \
                (b[0] - a[0]) * (p[1] - a[1]) / (b[1] - a[1]) + a[0]:
            result = not result
        j = i
    return result


buildings = []
for bi, b in enumerate(data["buildings"]):
    poly = footprint(b)
    box = (min(p[0] for p in poly), min(p[1] for p in poly),
           max(p[0] for p in poly), max(p[1] for p in poly))
    buildings.append((bi, poly, box))

hits = []
for prop in data["props"]:
    pid = prop["id"]
    if pid not in {"stopsign", "yieldsign", "speed25", "speed35",
                   "onewaysign", "donotenter", "keepright", "streetlight",
                   "avenuelamp", "palmtree"}:
        continue
    p = prop["pos"]
    for bi, poly, box in buildings:
        if p[0] < box[0] or p[0] > box[2] or p[1] < box[1] or p[1] > box[3]:
            continue
        if inside(p, poly):
            hits.append((pid, bi, [round(v, 1) for v in p]))
            break
print("prop centers inside buildings:", len(hits))
print("by type", dict(collections.Counter(h[0] for h in hits)))
for hit in hits[:150]:
    print(hit)
