#!/usr/bin/env python
"""Check generated map geometry against the actual island shoreline."""
import json
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import generate_large_city as legacy

path = sys.argv[1] if len(sys.argv) > 1 else "large_city.json"
data = json.load(open(path, encoding="utf-8"))
islands = legacy.load_islands()
edges = []
for island in islands:
    edges.extend(zip(island, island[1:] + island[:1]))


def on_land(x, y):
    return any(legacy.point_in_poly(x, y, island) for island in islands)


def shore_distance(p):
    return min(legacy.dist_point_polyline(p[0], p[1], [a, b]) for a, b in edges)


def samples(points, closed=False, step=1400.0):
    pairs = list(zip(points, points[1:]))
    if closed:
        pairs.append((points[-1], points[0]))
    for a, b in pairs:
        length = math.dist(a, b)
        count = max(1, int(math.ceil(length / step)))
        for k in range(count):
            t = k / count
            yield (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)
    if points:
        yield tuple(points[-1])


outside = []
tight = []
for i, road in enumerate(data["roads"]):
    half = road["width"] * 0.5 + 60.0
    worst = float("inf")
    bad = 0
    for p in samples(road["points"]):
        d = shore_distance(p)
        if not on_land(p[0], p[1]):
            bad += 1
            outside.append((i, p))
        worst = min(worst, d if on_land(p[0], p[1]) else -d)
    if worst < half:
        tight.append((i, round(worst, 1), round(half, 1), road["points"][:2]))
print("road center samples outside island:", len(outside), "roads", sorted(set(i for i, _ in outside)))
print("roads with shoreline clearance below asphalt half-width:", len(tight))
for row in tight[:40]:
    print(" ", row)

for kind, closed in (("buildings", True), ("floors", True)):
    bad = []
    for i, item in enumerate(data[kind]):
        pts = item.get("points")
        if not pts:
            x, y = item["pos"]
            w, h = item["size"]
            pts = [[x - w / 2, y - h / 2], [x + w / 2, y - h / 2],
                   [x + w / 2, y + h / 2], [x - w / 2, y + h / 2]]
        for p in samples(pts, closed=closed):
            if not on_land(p[0], p[1]):
                bad.append((i, p))
                break
    print(kind, "with perimeter samples outside island:", len(bad), bad[:30])

bad_props = [(i, p["id"], p["pos"]) for i, p in enumerate(data["props"])
             if not on_land(p["pos"][0], p["pos"][1])]
print("props outside island:", len(bad_props), bad_props[:30])
