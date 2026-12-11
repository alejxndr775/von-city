#!/usr/bin/env python
"""Find authored building footprints that physically overlap road asphalt."""
import json
import math
import sys

path = sys.argv[1] if len(sys.argv) > 1 else "large_city.json"
with open(path, encoding="utf-8") as f:
    data = json.load(f)


def clamp(v, lo=0.0, hi=1.0):
    return max(lo, min(hi, v))


def point_seg_dist(p, a, b):
    vx, vy = b[0] - a[0], b[1] - a[1]
    l2 = vx * vx + vy * vy
    if l2 < 1e-9:
        return math.dist(p, a)
    t = clamp(((p[0] - a[0]) * vx + (p[1] - a[1]) * vy) / l2)
    return math.hypot(p[0] - (a[0] + vx * t), p[1] - (a[1] + vy * t))


def orient(a, b, c):
    return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])


def seg_hit(a, b, c, d):
    o1, o2 = orient(a, b, c), orient(a, b, d)
    o3, o4 = orient(c, d, a), orient(c, d, b)
    if (o1 > 0) != (o2 > 0) and (o3 > 0) != (o4 > 0):
        return True
    # Distance checks also cover collinear/touching cases for this audit.
    return False


def seg_dist(a, b, c, d):
    if seg_hit(a, b, c, d):
        return 0.0
    return min(point_seg_dist(a, c, d), point_seg_dist(b, c, d),
               point_seg_dist(c, a, b), point_seg_dist(d, a, b))


def footprint(b):
    if b.get("points"):
        return [tuple(p) for p in b["points"]]
    x, y = b["pos"]
    w, h = b["size"]
    return [(x - w / 2, y - h / 2), (x + w / 2, y - h / 2),
            (x + w / 2, y + h / 2), (x - w / 2, y + h / 2)]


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


roads = []
for ri, r in enumerate(data["roads"]):
    pts = [tuple(p) for p in r["points"]]
    half = float(r["width"]) / 2 + 60
    for si, (a, b) in enumerate(zip(pts, pts[1:])):
        roads.append((ri, si, a, b, half,
                      (min(a[0], b[0]) - half, min(a[1], b[1]) - half,
                       max(a[0], b[0]) + half, max(a[1], b[1]) + half)))

hits = []
for bi, building in enumerate(data["buildings"]):
    poly = footprint(building)
    bx0 = min(p[0] for p in poly)
    by0 = min(p[1] for p in poly)
    bx1 = max(p[0] for p in poly)
    by1 = max(p[1] for p in poly)
    best = float("inf")
    culprit = None
    edges = list(zip(poly, poly[1:] + poly[:1]))
    for ri, si, a, b, half, box in roads:
        if bx1 < box[0] or box[2] < bx0 or by1 < box[1] or box[3] < by0:
            continue
        if inside(a, poly) or inside(b, poly):
            dist = 0.0
        else:
            dist = min(seg_dist(a, b, c, d) for c, d in edges)
        penetration = half - dist
        if penetration > 50 and penetration < best:
            best = penetration
            culprit = (ri, si, round(dist, 1), round(half, 1))
    if culprit:
        hits.append((bi, [round(v, 1) for v in building["pos"]],
                     [round(v, 1) for v in building["size"]],
                     round(best, 1), culprit))

print("building footprints overlapping asphalt by >50px:", len(hits))
for hit in sorted(hits, key=lambda h: -h[3])[:100]:
    print(hit)
