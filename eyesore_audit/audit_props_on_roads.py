#!/usr/bin/env python
"""List roadside prop centers standing in authored asphalt (read-only)."""
import collections
import json
import math
import sys

path = sys.argv[1] if len(sys.argv) > 1 else "large_city.json"
with open(path, encoding="utf-8") as f:
    data = json.load(f)
segments = []
for ri, road in enumerate(data["roads"]):
    pts = road["points"]
    half = road["width"] * 0.5 + 60.0
    for a, b in zip(pts, pts[1:]):
        box = (min(a[0], b[0]) - half, min(a[1], b[1]) - half,
               max(a[0], b[0]) + half, max(a[1], b[1]) + half)
        segments.append((ri, a, b, half, box))


def distance(p, a, b):
    vx, vy = b[0] - a[0], b[1] - a[1]
    l2 = vx * vx + vy * vy
    t = 0.0 if l2 < 1e-9 else max(0.0, min(1.0,
        ((p[0] - a[0]) * vx + (p[1] - a[1]) * vy) / l2))
    return math.hypot(p[0] - a[0] - vx * t, p[1] - a[1] - vy * t)


hits = []
for prop in data["props"]:
    pid = prop["id"]
    if pid not in {"stopsign", "yieldsign", "speed25", "speed35",
                   "onewaysign", "donotenter", "streetlight", "avenuelamp"}:
        continue
    p = prop["pos"]
    best = (float("inf"), None)
    for ri, a, b, half, box in segments:
        if p[0] < box[0] or p[0] > box[2] or p[1] < box[1] or p[1] > box[3]:
            continue
        penetration = half - distance(p, a, b)
        if penetration > 20 and penetration < best[0]:
            best = (penetration, ri)
    if best[1] is not None:
        hits.append((pid, round(best[0], 1), best[1],
                     [round(v, 1) for v in p]))
print("roadside prop centers inside asphalt by >20px:", len(hits))
print("by type", dict(collections.Counter(h[0] for h in hits)))
for hit in sorted(hits, key=lambda h: -h[1])[:120]:
    print(hit)
